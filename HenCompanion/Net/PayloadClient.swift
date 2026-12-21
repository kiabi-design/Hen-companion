import Foundation

/// Клиент собственного (необязательного) payload HEN Companion.
/// TCP 9023: STATUS / QUIT / LAUNCH / SWITCH / SPEEDTEST. BinLoader: 9090.
enum PayloadClient {
    static let payloadPort = 9023
    static let binloaderPort = 9090
    static let assetName = "hen-companion-payload"

    struct Status {
        var version = ""
        var titleId = ""
        var titleName = ""
        var userName = ""
        var onlineId = ""
        var firmware = ""
        var tempC = -1
        var socTempC = -1
        var fanPercent = -1
        var directMemBytes: Int64 = -1
        var freeBytes: Int64 = -1
        var totalBytes: Int64 = -1
        var consoleName = ""
        var uptimeSeconds: Int64 = -1
        var model = ""
    }

    struct LaunchResult {
        var ok = false
        var code = -1
        var error = ""
        var diag = ""
        var closedTitleId = ""
        var currentTitleId = ""
    }

    struct SpeedResult {
        var latencyMs: Int64 = -1
        var bytes: Int64 = 0
        var elapsedMs: Int64 = 0
        var error = ""
    }

    // MARK: JSON-помощники
    private static func s(_ j: [String: Any], _ k: String) -> String {
        if let v = j[k] as? String { return v }
        if let v = j[k] as? NSNumber { return v.stringValue }
        return ""
    }
    private static func i(_ j: [String: Any], _ k: String, _ d: Int) -> Int {
        if let v = j[k] as? NSNumber { return v.intValue }
        if let v = j[k] as? String, let n = Int(v) { return n }
        return d
    }
    private static func l(_ j: [String: Any], _ k: String, _ d: Int64) -> Int64 {
        if let v = j[k] as? NSNumber { return v.int64Value }
        if let v = j[k] as? String, let n = Int64(v) { return n }
        return d
    }
    private static func parse(_ line: String) -> [String: Any]? {
        guard let d = line.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return o
    }

    // MARK: STATUS
    static func probe(ip: String) -> Status? {
        do {
            let sock = try TCPSocket(host: ip, port: payloadPort, connectTimeout: 2.5, readTimeout: 3)
            defer { sock.close() }
            try sock.writeString("STATUS\n")
            guard let line = try sock.readLine(), !line.trimmingCharacters(in: .whitespaces).isEmpty,
                  let j = parse(line), s(j, "app") == "hen-companion" else { return nil }
            var st = Status()
            st.version = s(j, "version")
            st.titleId = s(j, "title_id")
            st.titleName = s(j, "title_name")
            st.userName = s(j, "user_name")
            st.onlineId = s(j, "online_id")
            st.firmware = s(j, "firmware")
            st.tempC = i(j, "temp_c", -1)
            st.socTempC = i(j, "soc_temp_c", -1)
            st.fanPercent = i(j, "fan_percent", -1)
            st.directMemBytes = l(j, "direct_mem_bytes", -1)
            st.freeBytes = l(j, "free_bytes", -1)
            st.totalBytes = l(j, "total_bytes", -1)
            st.consoleName = s(j, "console_name")
            st.uptimeSeconds = l(j, "uptime_seconds", -1)
            st.model = s(j, "model")
            return st
        } catch {
            return nil
        }
    }

    static func quit(ip: String) -> Bool {
        do {
            let sock = try TCPSocket(host: ip, port: payloadPort, connectTimeout: 2.5, readTimeout: 3)
            defer { sock.close() }
            try sock.writeString("QUIT\n")
            let line = try sock.readLine()
            return line?.contains("hen-companion") ?? false
        } catch { return false }
    }

    /// Отправка нашего payload в BinLoader. Пустые данные не отправляются никогда.
    static func sendToBinLoader(ip: String, payload: Data, port: Int = 9090) throws {
        if payload.isEmpty { throw NetError(L("Payload пуст", "Payload is empty")) }
        let sock = try TCPSocket(host: ip, port: port, connectTimeout: 4, readTimeout: 10)
        defer { sock.close() }
        try sock.writeAll(payload)
        sock.shutdownWrite()
    }

    static func bundledPayload() -> Data? {
        guard let url = Bundle.main.url(forResource: assetName, withExtension: "elf") else { return nil }
        return try? Data(contentsOf: url)
    }

    // MARK: Запуск / переключение игры
    static func launch(ip: String, titleId: String) -> LaunchResult {
        return launchCommand(ip: ip, command: "LAUNCH \(titleId)")
    }

    static func switchGame(ip: String, titleId: String, currentTitleId: String) -> LaunchResult {
        return launchCommand(ip: ip, command: "SWITCH \(titleId) \(currentTitleId)")
    }

    private static func launchCommand(ip: String, command: String) -> LaunchResult {
        var r = LaunchResult()
        do {
            let sock = try TCPSocket(host: ip, port: payloadPort, connectTimeout: 3, readTimeout: 30)
            defer { sock.close() }
            try sock.writeString(command + "\n")
            guard let line = try sock.readLine(), !line.trimmingCharacters(in: .whitespaces).isEmpty else {
                r.error = "no_reply"; return r
            }
            guard let j = parse(line), s(j, "app") == "hen-companion", s(j, "type") == "launch_result" else {
                r.error = "bad_reply"; return r
            }
            r.ok = (j["ok"] as? Bool) ?? ((j["ok"] as? NSNumber)?.boolValue ?? false)
            r.code = i(j, "code", -1)
            r.error = s(j, "error")
            r.closedTitleId = s(j, "closed_title_id")
            r.currentTitleId = s(j, "current_title_id")
            r.diag = "kill_rc=\(i(j, "kill_rc", -999)) close_wait_ms=\(l(j, "close_wait_ms", -1)) closed=\(r.closedTitleId) current=\(r.currentTitleId) user_source=\(s(j, "user_source")) init_rc=\(i(j, "init_rc", -999)) fg_rc=\(i(j, "fg_rc", -999)) login_rc=\(i(j, "login_rc", -999)) initial_rc=\(i(j, "initial_rc", -999))"
            return r
        } catch {
            r.error = shortError(error)
            return r
        }
    }

    // MARK: Тест скорости PS4 → интернет
    private static let speedLock = NSLock()
    private static var activeSpeedSocket: TCPSocket?

    static func cancelSpeedTest() {
        speedLock.lock()
        let sock = activeSpeedSocket
        speedLock.unlock()
        if let sock = sock {
            try? sock.writeString("CANCEL\n")
            sock.close()
        }
    }

    static func speedTest(ip: String, host: String, port: Int, path: String,
                          maxBytes: Int64, timeoutMs: Int,
                          progress: ((Int64, Int64) -> Void)?) -> SpeedResult {
        var result = SpeedResult()
        do {
            let sock = try TCPSocket(host: ip, port: payloadPort, connectTimeout: 3,
                                     readTimeout: TimeInterval(timeoutMs) / 1000 + 10)
            speedLock.lock(); activeSpeedSocket = sock; speedLock.unlock()
            defer {
                speedLock.lock(); activeSpeedSocket = nil; speedLock.unlock()
                sock.close()
            }
            try sock.writeString("SPEEDTEST \(host) \(port) \(path) \(maxBytes) \(timeoutMs)\n")
            while let line = try sock.readLine() {
                if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                guard let j = parse(line), s(j, "app") == "hen-companion" else { continue }
                let type = s(j, "type")
                if type == "speed_progress" {
                    progress?(l(j, "bytes", 0), l(j, "elapsed_ms", 0))
                } else if type == "speed_result" {
                    result.latencyMs = l(j, "latency_ms", -1)
                    result.bytes = l(j, "bytes", 0)
                    result.elapsedMs = l(j, "elapsed_ms", 0)
                    return result
                } else if type == "speed_error" {
                    result.error = s(j, "error").isEmpty ? "unknown" : s(j, "error")
                    return result
                }
            }
            result.error = "no_reply"
            return result
        } catch {
            result.error = shortError(error)
            return result
        }
    }
}
