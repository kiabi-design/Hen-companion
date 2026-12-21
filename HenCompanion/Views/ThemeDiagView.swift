import SwiftUI

/// Снимок настроек PS4 «до» и «после» смены темы и отчёт о различиях.
/// С консоли только читает, ничего на неё не пишет.
enum ThemeDiag {
    static let roots = ["/system_data/settings", "/system_data/priv/mms", "/user/home"]
    private static let skipDirs: Set<String> = ["savedata", "savedata_meta", "trophy"]
    private static let maxFile: Int64 = 8 * 1024 * 1024

    static var base: URL { Paths.dir(Paths.documents, "ThemeDiag") }
    static var report: URL { base.appendingPathComponent("report.txt") }
    private static func folder(_ name: String) -> URL { base.appendingPathComponent(name, isDirectory: true) }
    private static func done(_ name: String) -> URL { base.appendingPathComponent(name + ".list") }

    static var hasBefore: Bool { FileManager.default.fileExists(atPath: done("before").path) }

    static func clear() {
        try? FileManager.default.removeItem(at: base)
    }

    /// Возвращает число скачанных файлов.
    static func snapshot(ip: String, name: String, progress: @escaping (String) -> Void) throws -> Int {
        let fm = FileManager.default
        try? fm.removeItem(at: folder(name))
        try? fm.removeItem(at: done(name))

        var ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }

        var saved: [String] = []
        var notes: [String] = []

        func reconnect() throws {
            ftp.close()
            ftp = FtpClient(host: ip)
            try ftp.connect()
        }

        func walk(_ dir: String, _ depth: Int) throws {
            progress(dir)
            let entries: [FtpClient.Entry]
            do { entries = try ftp.listEntries(dir) }
            catch {
                notes.append("не открылась папка \(dir)")
                try reconnect()
                return
            }
            for e in entries {
                let path = dir + "/" + e.name
                if e.directory {
                    if depth < 6 && !skipDirs.contains(e.name) { try walk(path, depth + 1) }
                } else if !e.link {
                    if e.size > maxFile { notes.append("пропущен большой файл \(path)"); continue }
                    do {
                        let data = try ftp.download(path, maxBytes: Int(maxFile))
                        let dest = folder(name).appendingPathComponent(String(path.dropFirst()))
                        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try data.write(to: dest)
                        saved.append(path)
                    } catch {
                        notes.append("не скачался \(path)")
                        try reconnect()
                    }
                }
            }
        }

        for root in roots { try walk(root, 0) }
        if saved.isEmpty { throw NetError("Не скачано ни одного файла. Проверьте FTP.") }
        try (saved + notes.map { "# " + $0 }).joined(separator: "\n")
            .write(to: done(name), atomically: true, encoding: .utf8)
        return saved.count
    }

    static func compare() throws -> String {
        func load(_ name: String) throws -> (Set<String>, [String]) {
            let lines = try String(contentsOf: done(name), encoding: .utf8).components(separatedBy: "\n")
            return (Set(lines.filter { !$0.hasPrefix("#") }), lines.filter { $0.hasPrefix("#") })
        }
        let (before, notesBefore) = try load("before")
        let (after, notesAfter) = try load("after")
        var out: [String] = ["Отчёт о смене темы", ""]

        for p in after.subtracting(before).sorted() { out.append("НОВЫЙ: \(p)") }
        for p in before.subtracting(after).sorted() { out.append("ПРОПАЛ: \(p)") }

        for p in before.intersection(after).sorted() {
            let a = folder("before").appendingPathComponent(String(p.dropFirst()))
            let b = folder("after").appendingPathComponent(String(p.dropFirst()))
            let old = try Data(contentsOf: a)
            let new = try Data(contentsOf: b)
            if old == new { continue }
            out.append("")
            out.append("ИЗМЕНЁН: \(p) (\(old.count) → \(new.count) байт)")
            if SQLiteDB.looksLikeSqlite(a) && SQLiteDB.looksLikeSqlite(b) {
                out += databaseDiff(a, b)
            } else if old.count == new.count {
                out += byteDiff([UInt8](old), [UInt8](new))
            }
        }
        out.append("")
        out += notesBefore + notesAfter
        let text = out.joined(separator: "\n")
        try text.write(to: report, atomically: true, encoding: .utf8)

        // Сами копии содержат личные данные, после сравнения удаляем их.
        for name in ["before", "after"] {
            try? FileManager.default.removeItem(at: folder(name))
            try? FileManager.default.removeItem(at: done(name))
        }
        return text
    }

    private static func byteDiff(_ a: [UInt8], _ b: [UInt8]) -> [String] {
        func hex(_ x: ArraySlice<UInt8>) -> String { x.map { String(format: "%02X", $0) }.joined(separator: " ") }
        var out: [String] = []
        var i = 0
        while i < a.count && out.count < 15 {
            if a[i] != b[i] {
                let end = min(i + 16, a.count)
                out.append(String(format: "  0x%X: ", i) + hex(a[i..<end]) + " → " + hex(b[i..<end]))
                i = end
            } else {
                i += 1
            }
        }
        return out
    }

    private static func rows(_ db: SQLiteDB, _ table: String) -> Set<String> {
        guard let r = try? db.query("SELECT * FROM \"\(table)\"") else { return [] }
        let secret = ["token", "pass", "mail", "account", "birth"]
        return Set(r.rows.map { row in
            row.keys.sorted().map { key -> String in
                let hidden = secret.contains { key.contains($0) }
                return key + "=" + (hidden ? "***" : String((row[key]?.string ?? "").prefix(80)))
            }.joined(separator: "; ")
        })
    }

    private static func databaseDiff(_ a: URL, _ b: URL) -> [String] {
        guard let x = try? SQLiteDB(path: a.path), let y = try? SQLiteDB(path: b.path) else {
            return ["  базу открыть не удалось"]
        }
        var out: [String] = []
        for table in Set(x.tables()).union(y.tables()).sorted() {
            let old = rows(x, table), new = rows(y, table)
            if old == new { continue }
            out.append("  таблица \(table):")
            out += old.subtracting(new).sorted().prefix(20).map { "    - " + $0 }
            out += new.subtracting(old).sorted().prefix(20).map { "    + " + $0 }
        }
        return out
    }
}

struct ThemeDiagView: View {
    @EnvironmentObject var app: AppModel
    @State private var busy = false
    @State private var status = ""
    @State private var hasBefore = ThemeDiag.hasBefore
    @State private var result = (try? String(contentsOf: ThemeDiag.report, encoding: .utf8)) ?? ""

    var body: some View {
        List {
            Section {
                Button("1. Снять «до»") { run("before") }
                Button("2. Снять «после» и сравнить") { run("after") }
                    .disabled(!hasBefore)
            } footer: {
                Text("Между шагами смените тему на PS4 (Настройки → Темы) и подождите минуту. Не закрывайте приложение, пока идёт копирование.")
            }
            .disabled(busy || !app.connected)

            if busy || !status.isEmpty {
                Section {
                    HStack {
                        if busy { ProgressView() }
                        Text(status).font(.footnote)
                    }
                }
            }
            if !result.isEmpty {
                Section {
                    ShareLink("Отправить отчёт", item: ThemeDiag.report)
                    Button("Удалить всё", role: .destructive) {
                        ThemeDiag.clear()
                        result = ""
                        status = ""
                        hasBefore = false
                    }
                    Text(String(result.prefix(6000))).font(.caption2.monospaced()).textSelection(.enabled)
                } footer: {
                    Text("Перед отправкой просмотрите отчёт: в нём могут быть личные данные.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Поиск темы")
    }

    private func run(_ name: String) {
        let ip = app.ip
        busy = true
        status = "Подключаюсь…"
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            defer {
                busy = false
                hasBefore = ThemeDiag.hasBefore
                UIApplication.shared.isIdleTimerDisabled = false
            }
            do {
                let count = try await Task.detached {
                    try ThemeDiag.snapshot(ip: ip, name: name) { dir in
                        Task { @MainActor in if busy { status = dir } }
                    }
                }.value
                if name == "before" {
                    result = ""
                    status = "Готово: \(count) файлов. Теперь смените тему на PS4."
                } else {
                    status = "Сравниваю…"
                    result = try await Task.detached { try ThemeDiag.compare() }.value
                    status = "Отчёт готов."
                }
            } catch {
                status = shortError(error)
            }
        }
    }
}
