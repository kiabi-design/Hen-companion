import Foundation
import Darwin

struct NetError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension String {
    /// Первое совпадение регулярного выражения: массив групп (0 — всё совпадение).
    func regexMatch(_ pattern: String, options: NSRegularExpression.Options = []) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let ns = self as NSString
        guard let m = re.firstMatch(in: self, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        var out: [String] = []
        for i in 0..<m.numberOfRanges {
            let r = m.range(at: i)
            out.append(r.location == NSNotFound ? "" : ns.substring(with: r))
        }
        return out
    }

    func regexTest(_ pattern: String, options: NSRegularExpression.Options = []) -> Bool {
        return regexMatch(pattern, options: options) != nil
    }
}

/// Простой блокирующий TCP-сокет поверх BSD sockets (IPv4).
final class TCPSocket {
    private var fd: Int32 = -1
    private var rbuf = [UInt8]()
    private var rpos = 0

    init(host: String, port: Int, connectTimeout: TimeInterval = 4, readTimeout: TimeInterval = 15) throws {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>? = nil
        let rc = getaddrinfo(host, String(port), &hints, &res)
        guard rc == 0, let info = res else {
            throw NetError(L("Не удалось определить адрес \(host)", "Could not resolve address \(host)"))
        }
        defer { freeaddrinfo(info) }

        let s = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        guard s >= 0 else { throw NetError(L("Не удалось создать сокет", "Could not create a socket")) }

        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        let flags = fcntl(s, F_GETFL, 0)
        _ = fcntl(s, F_SETFL, flags | O_NONBLOCK)
        let cr = Darwin.connect(s, info.pointee.ai_addr, info.pointee.ai_addrlen)
        if cr != 0 {
            if errno != EINPROGRESS {
                let msg = String(cString: strerror(errno))
                Darwin.close(s)
                throw NetError(L("Нет соединения: \(msg)", "No connection: \(msg)"))
            }
            var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
            let pr = poll(&pfd, 1, Int32(connectTimeout * 1000))
            if pr <= 0 {
                Darwin.close(s)
                throw NetError(L("Тайм-аут соединения с \(host):\(port)", "Connection to \(host):\(port) timed out"))
            }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &len)
            if err != 0 {
                let msg = String(cString: strerror(err))
                Darwin.close(s)
                throw NetError(L("Нет соединения: \(msg)", "No connection: \(msg)"))
            }
        }
        _ = fcntl(s, F_SETFL, flags)
        self.fd = s
        setTimeout(readTimeout)
    }

    deinit { close() }

    func setTimeout(_ t: TimeInterval) {
        guard fd >= 0 else { return }
        let whole = Int(t)
        let micro = Int32((t - Double(whole)) * 1_000_000)
        var tv = timeval(tv_sec: whole, tv_usec: micro)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    func close() {
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
            fd = -1
        }
    }

    var isOpen: Bool { fd >= 0 }

    private func rawRecv(_ count: Int) throws -> [UInt8] {
        guard fd >= 0 else { throw NetError(L("Соединение закрыто", "Connection closed")) }
        var tmp = [UInt8](repeating: 0, count: count)
        while true {
            let n = tmp.withUnsafeMutableBytes { Darwin.recv(self.fd, $0.baseAddress, count, 0) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { throw NetError(L("Тайм-аут чтения", "Read timed out")) }
                throw NetError(String(cString: strerror(errno)))
            }
            if n == 0 { return [] }
            return Array(tmp[0..<n])
        }
    }

    /// Читает до max байт. Пустые данные = конец потока.
    func readSome(max: Int = 65536) throws -> Data {
        if rpos < rbuf.count {
            let n = Swift.min(max, rbuf.count - rpos)
            let d = Data(rbuf[rpos..<(rpos + n)])
            rpos += n
            if rpos >= rbuf.count { rbuf.removeAll(keepingCapacity: true); rpos = 0 }
            return d
        }
        return Data(try rawRecv(max))
    }

    /// Читает всё до закрытия соединения (с потолком).
    func readAll(limit: Int = Int.max) throws -> Data {
        var out = Data()
        while true {
            let chunk = try readSome(max: 65536)
            if chunk.isEmpty { break }
            out.append(chunk)
            if out.count > limit { throw NetError(L("Ответ слишком большой", "Response is too large")) }
        }
        return out
    }

    /// Строка до \n (без \r\n). nil — конец потока без данных.
    func readLine() throws -> String? {
        var line = [UInt8]()
        while true {
            if rpos >= rbuf.count {
                let chunk = try rawRecv(16384)
                if chunk.isEmpty {
                    return line.isEmpty ? nil : String(decoding: line, as: UTF8.self)
                }
                rbuf = chunk
                rpos = 0
            }
            let b = rbuf[rpos]
            rpos += 1
            if b == 10 { break }
            line.append(b)
        }
        if line.last == 13 { line.removeLast() }
        return String(decoding: line, as: UTF8.self)
    }

    func writeAll(_ data: Data) throws {
        guard fd >= 0 else { throw NetError(L("Соединение закрыто", "Connection closed")) }
        try data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            var off = 0
            while off < p.count {
                let n = Darwin.send(self.fd, p.baseAddress! + off, p.count - off, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK { throw NetError(L("Тайм-аут записи", "Write timed out")) }
                    throw NetError(String(cString: strerror(errno)))
                }
                off += n
            }
        }
    }

    func writeString(_ s: String) throws {
        try writeAll(Data(s.utf8))
    }

    func shutdownWrite() {
        if fd >= 0 { Darwin.shutdown(fd, SHUT_WR) }
    }
}

/// Запуск блокирующей работы вне кооперативного пула Swift concurrency.
func runBlocking<T>(_ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
        DispatchQueue.global(qos: .userInitiated).async {
            do { cont.resume(returning: try work()) }
            catch { cont.resume(throwing: error) }
        }
    }
}

func shortError(_ e: Error) -> String {
    let m = (e as? LocalizedError)?.errorDescription ?? e.localizedDescription
    return m.count > 160 ? String(m.prefix(160)) : m
}
