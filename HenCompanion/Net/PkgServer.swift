import Foundation
import Darwin

/// Локальный HTTP-сервер, раздающий один .pkg (с поддержкой Range/HEAD)
/// для Remote Package Installer на PS4.
final class PkgServer {
    private var listenFd: Int32 = -1
    private(set) var port: Int = 0
    private let fileURL: URL
    let fileSize: Int64
    private let lock = NSLock()
    private var stopped = false
    private var served: Int64 = 0
    private let slots = DispatchSemaphore(value: 4)

    var servedBytes: Int64 { lock.lock(); defer { lock.unlock() }; return served }

    init(fileURL: URL) throws {
        self.fileURL = fileURL
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        self.fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        if fileSize <= 0 { throw NetError(L("Файл пуст или недоступен", "File is empty or unavailable")) }
    }

    deinit { stop() }

    func start() throws {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw NetError(L("Не удалось создать сервер", "Could not create the server")) }
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = 0
        let brc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if brc != 0 { Darwin.close(s); throw NetError("bind: \(String(cString: strerror(errno)))") }
        if Darwin.listen(s, 8) != 0 { Darwin.close(s); throw NetError("listen: \(String(cString: strerror(errno)))") }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) }
        }
        port = Int(UInt16(bigEndian: bound.sin_port))
        listenFd = s
        let fd = s
        Thread.detachNewThread { [weak self] in self?.acceptLoop(fd: fd) }
    }

    func stop() {
        lock.lock()
        stopped = true
        let fd = listenFd
        listenFd = -1
        lock.unlock()
        if fd >= 0 { Darwin.close(fd) }
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    private func acceptLoop(fd: Int32) {
        while !isStopped {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, 1000)
            if pr <= 0 { continue }
            let client = Darwin.accept(fd, nil, nil)
            if client < 0 { continue }
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self = self else { Darwin.close(client); return }
                self.slots.wait()
                defer { self.slots.signal(); Darwin.close(client) }
                self.serve(client: client)
            }
        }
    }

    private func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        return data.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Bool in
            var off = 0
            while off < p.count {
                let n = Darwin.send(fd, p.baseAddress! + off, p.count - off, 0)
                if n < 0 { if errno == EINTR { continue }; return false }
                off += n
            }
            return true
        }
    }

    private func serve(client: Int32) {
        // Таймаут чтения запроса
        var tv = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var req = [UInt8]()
        var buf = [UInt8](repeating: 0, count: 4096)
        while req.count < 16384 {
            let n = buf.withUnsafeMutableBytes { Darwin.recv(client, $0.baseAddress, 4096, 0) }
            if n <= 0 { return }
            req.append(contentsOf: buf[0..<n])
            if req.count >= 4, String(decoding: req, as: UTF8.self).contains("\r\n\r\n") { break }
        }
        let text = String(decoding: req, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return }
        let method = String(parts[0]).uppercased()
        var start: Int64 = 0
        var end: Int64 = fileSize - 1
        var partial = false
        for l in lines.dropFirst() where l.lowercased().hasPrefix("range:") {
            if let m = l.regexMatch("bytes=(\\d*)-(\\d*)"), m.count >= 3 {
                if !m[1].isEmpty, let a = Int64(m[1]) {
                    start = a
                    if !m[2].isEmpty, let b = Int64(m[2]) { end = Swift.min(b, fileSize - 1) }
                    partial = true
                } else if m[1].isEmpty, !m[2].isEmpty, let suffix = Int64(m[2]) {
                    start = Swift.max(0, fileSize - suffix)
                    partial = true
                }
            }
        }
        if start >= fileSize || start > end {
            let h = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(fileSize)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = sendAll(client, Data(h.utf8))
            return
        }
        let length = end - start + 1
        var head = partial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        head += "Content-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\n"
        if partial { head += "Content-Range: bytes \(start)-\(end)/\(fileSize)\r\n" }
        head += "Content-Length: \(length)\r\nConnection: close\r\n\r\n"
        if !sendAll(client, Data(head.utf8)) { return }
        if method == "HEAD" { return }
        guard let h = try? FileHandle(forReadingFrom: fileURL) else { return }
        defer { try? h.close() }
        do { try h.seek(toOffset: UInt64(start)) } catch { return }
        var remaining = length
        while remaining > 0 && !isStopped {
            let want = Int(Swift.min(Int64(256 * 1024), remaining))
            // Без пула прочитанные куски копятся в памяти до конца передачи.
            let ok: Bool = autoreleasepool {
                guard let chunk = try? h.read(upToCount: want), !chunk.isEmpty else { return false }
                if !sendAll(client, chunk) { return false }
                remaining -= Int64(chunk.count)
                lock.lock(); served += Int64(chunk.count); lock.unlock()
                return true
            }
            if !ok { break }
        }
    }
}
