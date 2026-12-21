import Foundation
import Darwin

/// Локальный HTTP-сервер (только 127.0.0.1): превращает Range-запросы плеера
/// в FTP REST+RETR к PS4, поэтому видео играет «онлайн», без полной загрузки.
final class VideoProxy {
    private var listenFd: Int32 = -1
    private(set) var port: Int = 0
    private let ip: String
    private let remotePath: String
    private let totalSize: Int64
    private let mime: String
    private let lock = NSLock()
    private var stopped = false

    init(ip: String, remotePath: String, size: Int64) {
        self.ip = ip
        self.remotePath = remotePath
        self.totalSize = size
        let ext = (remotePath as NSString).pathExtension.lowercased()
        switch ext {
        case "mov": mime = "video/quicktime"
        case "m4v": mime = "video/x-m4v"
        case "webm": mime = "video/webm"
        default: mime = "video/mp4"
        }
    }

    deinit { stop() }

    var url: URL? {
        let ext = (remotePath as NSString).pathExtension
        return URL(string: "http://127.0.0.1:\(port)/video.\(ext.isEmpty ? "mp4" : ext)")
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func start() throws {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw NetError(L("Не удалось создать локальный сервер", "Could not create the local server")) }
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = UInt32(0x7F000001).bigEndian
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

    private func acceptLoop(fd: Int32) {
        while !isStopped {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&pfd, 1, 1000) <= 0 { continue }
            let client = Darwin.accept(fd, nil, nil)
            if client < 0 { continue }
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                defer { Darwin.close(client) }
                self?.serve(client: client)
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
        var tv = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var req = [UInt8]()
        var buf = [UInt8](repeating: 0, count: 4096)
        while req.count < 16384 {
            let n = buf.withUnsafeMutableBytes { Darwin.recv(client, $0.baseAddress, 4096, 0) }
            if n <= 0 { return }
            req.append(contentsOf: buf[0..<n])
            if String(decoding: req, as: UTF8.self).contains("\r\n\r\n") { break }
        }
        let text = String(decoding: req, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return }
        let method = String(parts[0]).uppercased()

        var start: Int64 = 0
        var end: Int64 = totalSize - 1
        var partial = false
        for l in lines.dropFirst() where l.lowercased().hasPrefix("range:") {
            if let m = l.regexMatch("bytes=(\\d*)-(\\d*)"), m.count >= 3 {
                if !m[1].isEmpty, let a = Int64(m[1]) {
                    start = a
                    if !m[2].isEmpty, let b = Int64(m[2]) { end = Swift.min(b, totalSize - 1) }
                    partial = true
                } else if m[1].isEmpty, !m[2].isEmpty, let suffix = Int64(m[2]) {
                    start = Swift.max(0, totalSize - suffix)
                    partial = true
                }
            }
        }
        if start >= totalSize || start > end {
            let h = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(totalSize)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = sendAll(client, Data(h.utf8))
            return
        }
        let length = end - start + 1
        var head = partial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        head += "Content-Type: \(mime)\r\nAccept-Ranges: bytes\r\n"
        if partial { head += "Content-Range: bytes \(start)-\(end)/\(totalSize)\r\n" }
        head += "Content-Length: \(length)\r\nConnection: close\r\n\r\n"
        if !sendAll(client, Data(head.utf8)) { return }
        if method == "HEAD" { return }

        // Данные с PS4: отдельное FTP-соединение на каждый Range-запрос.
        let ftp = FtpClient(host: ip)
        defer { ftp.close() }
        do {
            try ftp.connect()
            let data = try ftp.openRange(remotePath, offset: start)
            defer { data.close() }
            var remaining = length
            while remaining > 0 && !isStopped {
                let chunk = try data.readSome(max: Int(Swift.min(Int64(131072), remaining)))
                if chunk.isEmpty { break }
                if !sendAll(client, chunk) { break }
                remaining -= Int64(chunk.count)
            }
        } catch {
            // соединение оборвано плеером или консолью — плеер переспросит сам
        }
    }
}
