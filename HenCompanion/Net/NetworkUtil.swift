import Foundation
import Darwin

enum NetworkUtil {
    /// Локальный частный IPv4 телефона (предпочтительно en0).
    static func localIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var best: String? = nil
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            let ifa = p.pointee
            ptr = ifa.ifa_next
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            if !name.hasPrefix("en") && !name.hasPrefix("bridge") { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            if rc != 0 { continue }
            let ip = String(cString: host)
            if isPrivate(ip) {
                if name == "en0" { return ip }
                if best == nil { best = ip }
            }
        }
        return best
    }

    static func isPrivate(_ ip: String) -> Bool {
        if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") { return true }
        if let m = ip.regexMatch("^172\\.(\\d+)\\."), m.count > 1, let n = Int(m[1]) { return n >= 16 && n <= 31 }
        return false
    }

    static func subnetBase() -> String? {
        guard let ip = localIPv4(), let idx = ip.lastIndex(of: ".") else { return nil }
        return String(ip[ip.startIndex...idx])
    }

    static func isValidIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count != 4 { return false }
        for p in parts { guard let n = Int(p), n >= 0, n <= 255 else { return false } }
        return true
    }

    /// Баннер FTP-сервера (код 220) или nil.
    static func ftpBanner(ip: String) -> String? {
        do {
            let sock = try TCPSocket(host: ip, port: 2121, connectTimeout: 0.4, readTimeout: 0.7)
            defer { sock.close() }
            guard let line = try sock.readLine(), line.hasPrefix("220") else { return nil }
            return line
        } catch { return nil }
    }

    /// Поиск консолей в подсети (порт 2121). Блокирующий — вызывать через runBlocking.
    static func discover(isCancelled: @escaping () -> Bool,
                         progress: @escaping (Int, Int) -> Void) -> [String] {
        guard let base = subnetBase() else { return [] }
        let state = Box<(found: [String], done: Int)>((found: [], done: 0))
        let group = DispatchGroup()
        let sem = DispatchSemaphore(value: 48)
        let queue = DispatchQueue.global(qos: .userInitiated)
        for i in 1...254 {
            if isCancelled() { break }
            sem.wait()
            group.enter()
            queue.async {
                defer { sem.signal(); group.leave() }
                if isCancelled() { return }
                let ip = base + String(i)
                let hit = ftpBanner(ip: ip) != nil
                let d: Int = state.withLock { s in
                    if hit { s.found.append(ip) }
                    s.done += 1
                    return s.done
                }
                progress(d, 254)
            }
        }
        group.wait()
        let found = state.withLock { $0.found }
        return found.sorted { a, b in
            (Int(a.split(separator: ".").last ?? "0") ?? 0) < (Int(b.split(separator: ".").last ?? "0") ?? 0)
        }
    }

    /// Проверка порта TCP (RPI, BinLoader и т.п.).
    static func portOpen(ip: String, port: Int, timeout: TimeInterval = 1.5) -> Bool {
        if let s = try? TCPSocket(host: ip, port: port, connectTimeout: timeout, readTimeout: 1) {
            s.close()
            return true
        }
        return false
    }

    /// Первая строка ответа HTTP от RPI (порт 12800), либо nil.
    static func rpiProbe(ip: String) -> (open: Bool, ms: Int, firstLine: String) {
        let start = Date()
        guard let s = try? TCPSocket(host: ip, port: 12800, connectTimeout: 3, readTimeout: 2) else {
            return (false, 0, "")
        }
        defer { s.close() }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        try? s.writeString("GET / HTTP/1.0\r\nHost: \(ip)\r\n\r\n")
        let line = (try? s.readLine()) ?? ""
        return (true, ms, line)
    }
}

/// Потокобезопасный контейнер значения (для замыканий на фоновых очередях).
final class Box<T> {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func withLock<R>(_ f: (inout T) -> R) -> R {
        lock.lock(); defer { lock.unlock() }
        return f(&value)
    }
}
