import SwiftUI

enum Paths {
    static var caches: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }
    static var support: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static func dir(_ base: URL, _ name: String) -> URL {
        let u = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}

struct GameTitle: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var category: String = ""
    var version: String = ""
    var sizeBytes: Int64 = 0
    var patchSizeBytes: Int64 = 0
    var dlcSizeBytes: Int64 = 0
    var dlcCount: Int = 0
    var dbSizeBytes: Int64 = -1
    var isApp: Bool = false
    var order: Int = 0
    var sizeVersion: Int = 0
    /// Запись есть в базе консоли, но папки игры в /user/app нет.
    var dbOnly: Bool? = nil

    var measuredSize: Int64 { max(0, sizeBytes) + max(0, patchSizeBytes) + max(0, dlcSizeBytes) }
    var displaySize: Int64 { max(measuredSize, dbSizeBytes) }
}

struct Capture: Identifiable, Hashable {
    var remotePath: String
    var name: String
    var size: Int64
    var video: Bool
    var dateLabel: String
    var gameId: String
    var id: String { remotePath }

    /// Имя игры из имени файла «Игра_20261127105818.jpg».
    var gameFromName: String {
        if let m = name.regexMatch("^(.*)_(\\d{14})"), m.count > 1 { return m[1] }
        return ""
    }

    var date: Date? {
        if let m = name.regexMatch("_(\\d{14})"), m.count > 1 {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMddHHmmss"
            return f.date(from: m[1])
        }
        return nil
    }
}

struct ModItem: Identifiable, Hashable {
    var kind: String       // plugins | cheats | patches
    var name: String
    var path: String
    var size: Int64
    var enabled: Bool
    var titleId: String
    var scopes: [String] = []   // секции plugins.ini, где плагин включён
    var id: String { path }

    var isRenamedOff: Bool { let l = path.lowercased(); return l.hasSuffix(".disabled") || l.hasSuffix(".off") }
    /// Имя файла без .disabled/.off.
    var fileName: String {
        var n = name
        for s in [".disabled", ".off"] where n.lowercased().hasSuffix(s) { n = String(n.dropLast(s.count)) }
        return n
    }
    var baseName: String { (fileName as NSString).deletingPathExtension }
    var format: String { (fileName as NSString).pathExtension.lowercased() }
    /// Версия игры из имени чита: CUSA00000_01.09.json
    var cheatVersion: String {
        let parts = baseName.split(separator: "_")
        return parts.count > 1 ? String(parts[1]) : ""
    }
}

/// Разбор и правка plugins.ini — именно по нему GoldHEN загружает плагины.
enum PluginsIni {
    static let mark = ";hc-off "

    /// Строка вида «путь.prx», «путь.prx=true» или «путь.prx=false».
    private static func parse(_ line: String) -> (file: String, on: Bool)? {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t.hasPrefix(";") || t.hasPrefix("#") || t.hasPrefix("[") { return nil }
        let code = t.split(separator: ";").first.map(String.init) ?? ""
        let parts = code.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let path = parts.first, let file = path.split(separator: "/").last else { return nil }
        return (file.lowercased(), parts.count < 2 || parts[1].lowercased() != "false")
    }

    private static func header(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("["), let end = t.firstIndex(of: "]") else { return nil }
        return String(t[t.index(after: t.startIndex)..<end]).lowercased()
    }

    /// Секции (в нижнем регистре), в которых плагин включён.
    static func scopes(_ text: String, file: String) -> [String] {
        var section = "default"
        var out: [String] = []
        for line in text.components(separatedBy: "\n") {
            if let h = header(line) { section = h }
            else if let p = parse(line), p.file == file.lowercased(), p.on, !out.contains(section) { out.append(section) }
        }
        return out
    }

    /// Комментирует включающие строки плагина; section == nil — во всех секциях.
    private static func turnOff(_ text: String, file: String, section: String?) -> String {
        var current = "default"
        let lines = text.components(separatedBy: "\n").map { line -> String in
            if let h = header(line) { current = h; return line }
            if let p = parse(line), p.file == file.lowercased(), p.on, section == nil || section == current {
                return mark + line
            }
            return line
        }
        return lines.joined(separator: "\n")
    }

    private static func add(_ text: String, file: String, path: String, section: String) -> String {
        if scopes(text, file: file).contains(section.lowercased()) { return text }
        var current = "default"
        // Убираем прежние «=false» и отключённые нами строки этой секции.
        var lines = text.components(separatedBy: "\n").filter { line in
            if let h = header(line) { current = h; return true }
            if current != section.lowercased() { return true }
            let bare = line.hasPrefix(mark) ? String(line.dropFirst(mark.count)) : line
            return parse(bare)?.file != file.lowercased()
        }
        let eol = text.contains("\r\n") ? "\r" : ""
        if let h = lines.firstIndex(where: { header($0) == section.lowercased() }) {
            lines.insert(path + eol, at: h + 1)
        } else {
            while lines.last == "" { lines.removeLast() }
            lines += ["[\(section)]" + eol, path + eol, ""]
        }
        return lines.joined(separator: "\n")
    }

    /// game == nil — для всех игр, иначе только для этой игры.
    static func set(_ text: String, file: String, path: String, enabled: Bool,
                    game: String?, allGames: [String]) throws -> String {
        guard let id = game else {
            return enabled ? add(text, file: file, path: path, section: "default")
                           : turnOff(text, file: file, section: nil)
        }
        if enabled {
            if scopes(text, file: file).contains("default") { return text }
            return add(text, file: file, path: path, section: id)
        }
        var out = turnOff(text, file: file, section: id.lowercased())
        if scopes(out, file: file).contains("default") {
            // Исключить одну игру из [default] нельзя: переносим плагин в секции остальных игр.
            let others = allGames.filter { $0.caseInsensitiveCompare(id) != .orderedSame }
            if others.isEmpty { throw NetError(L("Сначала загрузите библиотеку игр", "Load the game library first")) }
            out = turnOff(out, file: file, section: "default")
            for other in others { out = add(out, file: file, path: path, section: other) }
        }
        return out
    }
}

struct PayloadFile: Identifiable, Hashable {
    var name: String
    var path: String      // путь на PS4 или файл на телефоне
    var size: Int64
    var remote: Bool
    /// Для файлов на телефоне — по имени (путь меняется между установками).
    var id: String { remote ? "ps4:" + path : "phone:" + name }
}

struct LogEntry: Codable, Identifiable {
    var id = UUID()
    var time: Date
    var tag: String
    var text: String
}

struct FileNode: Identifiable, Hashable {
    var name: String
    var path: String
    var directory: Bool
    var link: Bool
    var size: Int64
    var dateLabel: String
    var id: String { path }
}

func formatBytes(_ b: Int64) -> String {
    if b < 0 { return "—" }
    return b.formatted(.byteCount(style: .file, allowedUnits: [.bytes, .kb, .mb, .gb, .tb])
        .locale(AppLanguage.locale))
}

func formatDuration(_ seconds: Int64) -> String {
    if seconds < 0 { return "—" }
    let d = seconds / 86400, h = (seconds % 86400) / 3600, m = (seconds % 3600) / 60
    if d > 0 { return L("\(d) д \(h) ч", "\(d) d \(h) h") }
    if h > 0 { return L("\(h) ч \(m) мин", "\(h) h \(m) min") }
    return L("\(m) мин", "\(m) min")
}

func joinPath(_ dir: String, _ name: String) -> String {
    dir.hasSuffix("/") ? dir + name : dir + "/" + name
}

func parentPath(_ path: String) -> String {
    if path == "/" || path.isEmpty { return "/" }
    guard let idx = path.lastIndex(of: "/") else { return "/" }
    let p = String(path[path.startIndex..<idx])
    return p.isEmpty ? "/" : p
}

func isCriticalPath(_ path: String) -> Bool {
    let p = path.lowercased()
    return p == "/" || p.hasPrefix("/system") || p.hasPrefix("/mnt") || p.hasPrefix("/dev") || p.hasPrefix("/proc")
}

func isBlockedDelete(_ path: String) -> Bool {
    let p = path.lowercased()
    return ["/", "/system", "/system_data", "/user", "/data", "/mnt", "/user/home", "/user/app"].contains(p)
}

// MARK: Тема

enum ThemeKind: String, CaseIterable, Identifiable {
    case ps5, ps4, vice
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ps5: return L("PS5 — электрик-синий", "PS5 — electric blue")
        case .ps4: return L("PS4 — минимализм", "PS4 — minimal")
        case .vice: return "Vice Neon"
        }
    }
}

struct Theme {
    var bg: Color
    var card: Color
    var accent: Color
    var text: Color
    var muted: Color
    var good: Color
    var bad: Color
    var warn: Color

    static func make(_ k: ThemeKind) -> Theme {
        switch k {
        case .ps5:
            return Theme(bg: Color(hex: 0x070B16), card: Color(hex: 0x111A31), accent: Color(hex: 0x2F80FF),
                         text: .white, muted: Color(hex: 0x8D9AB8), good: Color(hex: 0x2ED573),
                         bad: Color(hex: 0xFF5A5F), warn: Color(hex: 0xFFB020))
        case .ps4:
            return Theme(bg: Color(hex: 0x101114), card: Color(hex: 0x1B1D22), accent: Color(hex: 0x0070D1),
                         text: .white, muted: Color(hex: 0x9AA0AA), good: Color(hex: 0x3DDC84),
                         bad: Color(hex: 0xE5484D), warn: Color(hex: 0xF5A524))
        case .vice:
            return Theme(bg: Color(hex: 0x0E0824), card: Color(hex: 0x1C1040), accent: Color(hex: 0xFF2E93),
                         text: .white, muted: Color(hex: 0xA79BD0), good: Color(hex: 0x00E5A8),
                         bad: Color(hex: 0xFF4D6D), warn: Color(hex: 0xFFD166))
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255.0,
                  green: Double((hex >> 8) & 0xFF) / 255.0,
                  blue: Double(hex & 0xFF) / 255.0,
                  opacity: 1)
    }
}
