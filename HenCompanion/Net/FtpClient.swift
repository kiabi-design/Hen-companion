import Foundation

/// Минимальный FTP-клиент для сервера GoldHEN (порт 2121):
/// анонимный вход, пассивный режим, LIST/RETR/STOR и т.д.
final class FtpClient {

    struct Entry: Hashable {
        let name: String
        let directory: Bool
        let link: Bool
        let size: Int64
        let dateLabel: String
    }

    /// Не более двух одновременных FTP-соединений: сервер GoldHEN
    /// иначе перегружается.
    private static let gate = DispatchSemaphore(value: 2)
    private var gateHeld = false

    let host: String
    let port: Int
    private var control: TCPSocket?
    private(set) var banner = ""
    private(set) var connectMs = -1

    init(host: String, port: Int = 2121) {
        self.host = host
        self.port = port
    }

    deinit { close() }

    // MARK: Подключение

    func connect() throws {
        if FtpClient.gate.wait(timeout: .now() + 60) == .timedOut {
            throw NetError(L("Очередь FTP занята (тайм-аут)", "FTP queue is busy (timeout)"))
        }
        gateHeld = true
        do { try connectLocked() }
        catch { close(); throw error }
    }

    private func connectLocked() throws {
        let start = Date()
        control = try TCPSocket(host: host, port: port, connectTimeout: 4, readTimeout: 15)
        banner = try readReplyText()
        connectMs = Int(Date().timeIntervalSince(start) * 1000)
        var code = try command("USER anonymous")
        if code == 331 { code = try command("PASS ps4companion@localhost") }
        if code != 230 && code != 202 {
            throw NetError(L("FTP отказал во входе (код \(code))", "FTP login refused (code \(code))"))
        }
        _ = try command("TYPE I")
    }

    func close() {
        if let c = control, c.isOpen {
            try? c.writeString("QUIT\r\n")
            c.close()
        }
        control = nil
        if gateHeld {
            gateHeld = false
            FtpClient.gate.signal()
        }
    }

    // MARK: Команды

    @discardableResult
    private func command(_ cmd: String) throws -> Int {
        return parseCode(try commandText(cmd))
    }

    private func commandText(_ cmd: String) throws -> String {
        guard let c = control else { throw NetError(L("FTP не подключён", "FTP is not connected")) }
        try c.writeString(cmd + "\r\n")
        return try readReplyText()
    }

    private func readReply() throws -> Int {
        return parseCode(try readReplyText())
    }

    private func readReplyText() throws -> String {
        guard let c = control else { throw NetError(L("FTP не подключён", "FTP is not connected")) }
        var lines: [String] = []
        while let line = try c.readLine() {
            lines.append(line)
            let chars = Array(line)
            if chars.count >= 4, chars[0].isNumber, chars[3] == " " { break }
            if chars.count < 4 { break }
        }
        if lines.isEmpty { throw NetError(L("FTP закрыл соединение без ответа", "FTP closed the connection without a reply")) }
        return lines.joined(separator: "\n")
    }

    private func parseCode(_ reply: String) -> Int {
        if reply.count < 3 { return -1 }
        return Int(reply.prefix(3)) ?? -1
    }

    private func openDataSocket() throws -> TCPSocket {
        let reply = try commandText("PASV")
        guard reply.hasPrefix("227") else {
            throw NetError(L("PASV отклонён: \(reply.trimmingCharacters(in: .whitespacesAndNewlines))", "PASV rejected: \(reply.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
        guard let m = reply.regexMatch("\\((\\d+),(\\d+),(\\d+),(\\d+),(\\d+),(\\d+)\\)"),
              m.count >= 7, let p1 = Int(m[5]), let p2 = Int(m[6]) else {
            throw NetError(L("Не удалось разобрать ответ PASV", "Could not parse the PASV reply"))
        }
        // IP из ответа игнорируем — используем хост управляющего канала.
        return try TCPSocket(host: host, port: p1 * 256 + p2, connectTimeout: 4, readTimeout: 15)
    }

    func rawCommand(_ cmd: String) throws -> String { try commandText(cmd) }

    // MARK: Списки

    func listRaw(_ path: String) throws -> [String] {
        let data = try openDataSocket()
        let code = try command("LIST \(path)")
        if code >= 400 {
            data.close()
            throw NetError(L("LIST \(path) отклонён (код \(code))", "LIST \(path) rejected (code \(code))"))
        }
        var all = Data()
        do { all = try data.readAll(limit: 64 * 1024 * 1024) }
        catch { data.close(); throw error }
        data.close()
        _ = try? readReply()
        let text = String(decoding: all, as: UTF8.self)
        // "\r\n" в Swift — один Character, поэтому делим по isNewline.
        return text.split(whereSeparator: { $0.isNewline })
            .map { String($0) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    func listNames(_ path: String) throws -> [String] {
        var out: [String] = []
        for line in try listRaw(path) {
            if let n = FtpClient.parseListName(line), n != ".", n != ".." { out.append(n) }
        }
        return out
    }

    func listEntries(_ path: String) throws -> [Entry] {
        var out: [Entry] = []
        for line in try listRaw(path) {
            if let e = FtpClient.parseListEntry(line), e.name != ".", e.name != ".." { out.append(e) }
        }
        return out
    }

    private static let months: Set<String> = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func parseListEntry(_ line: String) -> Entry? {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        // MLSD
        if t.lowercased().hasPrefix("type=") && t.contains(";") {
            if let r = t.range(of: "; ") {
                let facts = String(t[t.startIndex..<r.lowerBound]).lowercased()
                let name = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                var size: Int64 = -1
                if let m = facts.regexMatch("size=(\\d+)"), m.count > 1, let v = Int64(m[1]) { size = v }
                let dir = facts.contains("type=dir") || facts.contains("type=cdir") || facts.contains("type=pdir")
                let link = facts.contains("type=link") || facts.contains("type=slink")
                return Entry(name: name, directory: dir, link: link, size: size, dateLabel: "")
            }
        }
        let parts = t.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let unix = parts.count >= 6 && parts[0].count >= 10
            && (parts[0].hasPrefix("d") || parts[0].hasPrefix("-") || parts[0].hasPrefix("l"))
        if unix {
            let dir = parts[0].hasPrefix("d")
            let link = parts[0].hasPrefix("l")
            var month = -1
            if parts.count > 3 {
                for i in 1..<(parts.count - 2) where months.contains(parts[i]) { month = i; break }
            }
            var size: Int64 = -1
            var date = ""
            var name: String
            if month > 0 && month + 3 < parts.count {
                size = Int64(parts[month - 1]) ?? -1
                date = parts[month] + " " + parts[month + 1] + " " + parts[month + 2]
                name = parts[(month + 3)...].joined(separator: " ")
            } else {
                name = parseListName(t) ?? ""
            }
            if let r = name.range(of: " -> ") { name = String(name[name.startIndex..<r.lowerBound]) }
            if name.isEmpty { return nil }
            return Entry(name: name, directory: dir, link: link, size: size, dateLabel: date)
        }
        guard let name = parseListName(t), !name.isEmpty else { return nil }
        return Entry(name: name, directory: false, link: false, size: -1, dateLabel: "")
    }

    static func parseListName(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        if t.lowercased().hasPrefix("type=") {
            if let r = t.range(of: "; ") { return String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces) }
            return t
        }
        let parts = t.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let unix = parts.count >= 6 && parts[0].count >= 10
            && (parts[0].hasPrefix("d") || parts[0].hasPrefix("-") || parts[0].hasPrefix("l"))
        if unix {
            var month = -1
            if parts.count > 3 {
                for i in 1..<(parts.count - 2) where months.contains(parts[i]) { month = i; break }
            }
            if month > 0 && month + 3 < parts.count {
                let n = parts[(month + 3)...].joined(separator: " ")
                if let r = n.range(of: " -> ") { return String(n[n.startIndex..<r.lowerBound]) }
                return n
            }
        }
        return t
    }

    // MARK: Файловые операции

    @discardableResult func deleteFile(_ path: String) throws -> Int { try command("DELE \(path)") }
    @discardableResult func removeDir(_ path: String) throws -> Int { try command("RMD \(path)") }
    @discardableResult func mkdir(_ path: String) throws -> Int { try command("MKD \(path)") }

    @discardableResult
    func rename(from: String, to: String) throws -> Int {
        let code = try command("RNFR \(from)")
        if code >= 400 { return code }
        return try command("RNTO \(to)")
    }

    func mkdirs(_ remoteDir: String) throws {
        var cur = ""
        for part in remoteDir.split(separator: "/") {
            cur += "/" + part
            _ = try command("MKD \(cur)")
        }
    }

    func size(_ path: String) -> Int64 {
        if let r = try? commandText("SIZE \(path)"), r.hasPrefix("213") {
            return Int64(r.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
        }
        return -1
    }

    func mdtm(_ path: String) -> String {
        if let r = try? commandText("MDTM \(path)"), r.hasPrefix("213") {
            return r.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    /// Открывает файл с заданного смещения (PASV → REST → RETR) для потокового
    /// чтения. Возвращает сокет данных; вызывающий закрывает его и затем close().
    func openRange(_ path: String, offset: Int64) throws -> TCPSocket {
        // PASV до REST: на GoldHEN обратный порядок сбрасывает смещение.
        let data = try openDataSocket()
        if offset > 0 {
            let rest = try command("REST \(offset)")
            if rest >= 400 { data.close(); throw NetError("REST \(offset) → \(rest)") }
        }
        let code = try command("RETR \(path)")
        if code >= 400 { data.close(); throw NetError(L("Файл не найден: \(path) (код \(code))", "File not found: \(path) (code \(code))")) }
        return data
    }

    /// Скачивает файл целиком в память (с потолком размера).
    func download(_ path: String, maxBytes: Int) throws -> Data {
        let data = try openDataSocket()
        let code = try command("RETR \(path)")
        if code >= 400 {
            data.close()
            throw NetError(L("Файл не найден: \(path) (код \(code))", "File not found: \(path) (code \(code))"))
        }
        var out = Data()
        do {
            while true {
                let chunk = try data.readSome(max: 16384)
                if chunk.isEmpty { break }
                out.append(chunk)
                if out.count > maxBytes {
                    data.close()
                    throw NetError(L("Файл больше \(maxBytes / 1024) КБ: \(path)", "File is larger than \(maxBytes / 1024) KB: \(path)"))
                }
            }
        } catch { data.close(); throw error }
        data.close()
        _ = try? readReply()
        return out
    }

    /// Скачивает файл на диск с прогрессом (принимает отмену).
    @discardableResult
    func downloadToFile(_ path: String, dest: URL,
                        progress: ((Int64, Int64) -> Void)? = nil,
                        isCancelled: (() -> Bool)? = nil) throws -> Int64 {
        let total = size(path)
        let data = try openDataSocket()
        let code = try command("RETR \(path)")
        if code >= 400 {
            data.close()
            throw NetError(L("Файл не найден: \(path) (код \(code))", "File not found: \(path) (code \(code))"))
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
        fm.createFile(atPath: dest.path, contents: nil)
        let handle = try FileHandle(forWritingTo: dest)
        var received: Int64 = 0
        do {
            while true {
                if let c = isCancelled, c() { throw NetError(L("Отменено", "Cancelled")) }
                let chunk = try data.readSome(max: 65536)
                if chunk.isEmpty { break }
                try handle.write(contentsOf: chunk)
                received += Int64(chunk.count)
                progress?(received, total)
            }
        } catch {
            try? handle.close()
            data.close()
            throw error
        }
        try? handle.close()
        data.close()
        let done = (try? readReply()) ?? 0
        if done >= 400 { throw NetError(L("Загрузка не подтверждена (код \(done))", "Download not confirmed (code \(done))")) }
        if total > 0 && received != total {
            throw NetError(L("Размер не совпал: получено \(received) Б из \(total) Б", "Size mismatch: received \(received) B of \(total) B"))
        }
        return received
    }

    /// Отправляет файл с диска на консоль.
    func upload(remotePath: String, from fileURL: URL,
                progress: ((Int64, Int64) -> Void)? = nil,
                isCancelled: (() -> Bool)? = nil) throws {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let total = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
        let data = try openDataSocket()
        let code = try command("STOR \(remotePath)")
        if code >= 400 {
            data.close()
            throw NetError(L("Отправка \(remotePath) отклонена (код \(code))", "Upload of \(remotePath) rejected (code \(code))"))
        }
        let handle = try FileHandle(forReadingFrom: fileURL)
        var sent: Int64 = 0
        do {
            while true {
                if let c = isCancelled, c() { throw NetError(L("Отменено", "Cancelled")) }
                let more: Bool = try autoreleasepool {
                    guard let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty else { return false }
                    try data.writeAll(chunk)
                    sent += Int64(chunk.count)
                    progress?(sent, total)
                    return true
                }
                if !more { break }
            }
        } catch {
            try? handle.close()
            data.close()
            throw error
        }
        try? handle.close()
        data.shutdownWrite()
        data.close()
        let done = (try? readReply()) ?? 0
        if done >= 400 { throw NetError(L("Отправка не подтверждена (код \(done))", "Upload not confirmed (code \(done))")) }
    }

    func upload(remotePath: String, data bytes: Data) throws {
        let data = try openDataSocket()
        let code = try command("STOR \(remotePath)")
        if code >= 400 {
            data.close()
            throw NetError(L("Отправка \(remotePath) отклонена (код \(code))", "Upload of \(remotePath) rejected (code \(code))"))
        }
        do { try data.writeAll(bytes) } catch { data.close(); throw error }
        data.shutdownWrite()
        data.close()
        let done = (try? readReply()) ?? 0
        if done >= 400 { throw NetError(L("Отправка не подтверждена (код \(done))", "Upload not confirmed (code \(done))")) }
    }

    /// Скачивает не более maxBytes и выбрасывает данные (тест скорости сети).
    func downloadLimited(_ path: String, maxBytes: Int64,
                         progress: ((Int64, Int64) -> Void)? = nil,
                         isCancelled: (() -> Bool)? = nil) throws -> Int64 {
        let data = try openDataSocket()
        let code = try command("RETR \(path)")
        if code >= 400 {
            data.close()
            throw NetError(L("Файл не найден: \(path) (код \(code))", "File not found: \(path) (code \(code))"))
        }
        var received: Int64 = 0
        do {
            while received < maxBytes {
                if let c = isCancelled, c() { break }
                let chunk = try data.readSome(max: 65536)
                if chunk.isEmpty { break }
                received += Int64(chunk.count)
                progress?(received, maxBytes)
            }
        } catch { data.close(); close(); throw error }
        data.close()
        close()
        return Swift.min(received, maxBytes)
    }
}
