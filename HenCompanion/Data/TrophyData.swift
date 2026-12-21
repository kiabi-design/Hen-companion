import Foundation

/// Модель и разбор базы трофеев PS4 (trophy_local.db).
/// Схема различается между прошивками/инструментами, поэтому чтение гибкое.
enum TrophyData {
    static let platinum = 1, gold = 2, silver = 3, bronze = 4

    struct Item: Identifiable, Hashable, Codable {
        var id: String = ""
        var name = ""
        var description = ""
        var grade = 0
        var unlocked = false
        var hidden = false
        var unlockTime = ""
        var uid = UUID()
        static func == (a: Item, b: Item) -> Bool { a.uid == b.uid }
        func hash(into h: inout Hasher) { h.combine(uid) }
    }

    struct TrophySet: Identifiable, Codable {
        var id = UUID()
        var userId = ""
        var key = ""
        var npCommId = ""
        var titleId = ""
        var name = ""
        var total = 0
        var unlocked = 0
        var progress = 0
        var gradeUnlocked = [Int](repeating: 0, count: 5)
        var gradeTotal = [Int](repeating: 0, count: 5)
        var lastUnlocked = ""
        var items: [Item] = []
        var missing: Int { max(0, total - unlocked) }
        var isPlatinumEarned: Bool { gradeUnlocked[1] > 0 }
    }

    struct Result: Codable {
        var sets: [TrophySet] = []
        var gradeUnlocked = [Int](repeating: 0, count: 5)
        var gradeTotal = [Int](repeating: 0, count: 5)
        var totalUnlocked = 0
        var totalTrophies = 0
        var schemaRecognized = false
    }

    struct RecentUnlock: Identifiable {
        var id = UUID()
        var set: TrophySet
        var item: Item
        var hasDate: Bool { !item.unlockTime.isEmpty }
    }

    typealias Row = SQLiteDB.Row

    // MARK: Сборка

    static func build(userId: String, titleRows: [Row], flagRows: [Row]) -> Result {
        var result = Result()
        var sets: [TrophySet] = []
        var byKey: [String: Int] = [:]

        func register(_ idx: Int) {
            let s = sets[idx]
            if !s.key.isEmpty { byKey[s.key] = idx }
            if !s.npCommId.isEmpty { byKey[s.npCommId] = idx }
            if !s.titleId.isEmpty { byKey[s.titleId] = idx }
        }

        for row in titleRows {
            var set = TrophySet()
            set.userId = userId
            set.key = firstString(row, "id", "trophy_title_id", "title_index", "index", "set_id")
            let titleIdCol = firstString(row, "title_id", "np_title_id", "titleid", "np_comm_id",
                                         "np_communication_id", "communication_id")
            if set.key.isEmpty && isNumeric(titleIdCol) { set.key = titleIdCol }
            set.npCommId = findPattern(row, "NPWR[0-9]{5}_[0-9]{2}")
            set.titleId = findPattern(row, "[A-Z]{4}[0-9]{5}")
            set.name = firstString(row, "title_name", "name", "trophy_title_name", "game_name", "title")
            if set.name.regexTest("^NPWR[0-9]{5}_[0-9]{2}$") || set.name.regexTest("^[A-Z]{4}[0-9]{5}$") {
                set.name = ""
            }
            if set.name.isEmpty {
                set.name = !set.npCommId.isEmpty ? set.npCommId : (!set.titleId.isEmpty ? set.titleId : set.key)
            }
            set.total = Int(firstLong(row, -1, "trophy_num", "total_trophy_num", "defined_trophy_num", "num_trophies", "trophy_count", "total"))
            set.unlocked = Int(firstLong(row, -1, "unlocked_trophy_num", "earned_trophy_num", "unlocked_num", "earned_num"))
            let progress = firstLong(row, -1, "progress", "percentage", "percent")
            if progress >= 0 && progress <= 100 { set.progress = Int(progress) }
            readGradeCounts(row, &set)
            if set.total < 0 { set.total = 0 }
            if set.unlocked < 0 { set.unlocked = 0 }
            sets.append(set)
            register(sets.count - 1)
        }

        if !flagRows.isEmpty {
            var zeroBased = false
            for row in flagRows {
                if let g = firstValue(row, "grade", "trophy_grade", "type", "trophy_type"),
                   case .int(let v) = g, v == 0 { zeroBased = true; break }
            }
            for row in flagRows {
                let groupKey = firstString(row, "trophy_title_id", "title_id", "set_id", "title_index",
                                           "parent_id", "np_comm_id", "np_communication_id")
                var idx = byKey[groupKey]
                if idx == nil {
                    var set = TrophySet()
                    set.userId = userId
                    set.key = groupKey
                    if let m = groupKey.regexMatch("NPWR[0-9]{5}_[0-9]{2}") { set.npCommId = m[0] }
                    if let m = groupKey.regexMatch("[A-Z]{4}[0-9]{5}") { set.titleId = m[0] }
                    set.name = firstString(row, "title_name", "game_name")
                    if set.name.isEmpty { set.name = !set.npCommId.isEmpty ? set.npCommId : groupKey }
                    sets.append(set)
                    register(sets.count - 1)
                    idx = sets.count - 1
                }
                var item = Item()
                item.id = firstString(row, "trophy_id", "id", "index", "trophy_index")
                item.name = firstString(row, "trophy_name", "name", "title")
                item.description = firstString(row, "description", "detail", "trophy_detail", "desc")
                item.grade = parseGrade(firstValue(row, "grade", "trophy_grade", "type", "trophy_type"), zeroBased)
                var timeRaw = firstValue(row, "time_stamp", "time_unlocked", "unlocked_time", "unlock_time",
                                         "earned_time", "date_unlocked", "unlock_timestamp",
                                         "unlocked_timestamp", "timestamp", "time_unlock", "unlocktime")
                if timeRaw == nil {
                    // Запасной вариант: любая колонка со временем/датой (кроме синхронизации и создания).
                    for k in row.keys.sorted() where (k.contains("time") || k.contains("stamp") || k.contains("date"))
                        && !k.contains("sync") && !k.contains("creat") && !k.contains("updat") {
                        if let v = row[k], let n = v.int64, n > 0 || v.string.count > 6 { timeRaw = v; break }
                    }
                }
                let flag = firstLong(row, -1, "unlocked", "earned", "is_unlocked", "unlock_flag")
                if flag >= 0 {
                    item.unlocked = flag != 0
                } else if let t = timeRaw {
                    let s = t.string.trimmingCharacters(in: .whitespaces)
                    item.unlocked = !s.isEmpty && s != "0"
                }
                item.hidden = firstLong(row, 0, "hidden", "is_hidden") != 0
                if item.unlocked { item.unlockTime = bestUnlockTime(row) }
                sets[idx!].items.append(item)
            }
        }

        for var set in sets {
            recompute(&set)
            result.sets.append(set)
            result.totalUnlocked += set.unlocked
            result.totalTrophies += set.total
            for g in 1...4 {
                result.gradeUnlocked[g] += set.gradeUnlocked[g]
                result.gradeTotal[g] += set.gradeTotal[g]
            }
        }
        result.sets.sort { a, b in
            if a.progress != b.progress { return a.progress > b.progress }
            if a.unlocked != b.unlocked { return a.unlocked > b.unlocked }
            return a.name.lowercased() < b.name.lowercased()
        }
        result.schemaRecognized = !result.sets.isEmpty
        return result
    }

    /// Пересчёт итогов набора по списку трофеев (трофеи главнее счётчиков).
    static func recompute(_ set: inout TrophySet) {
        if !set.items.isEmpty {
            set.total = set.items.count
            set.unlocked = 0
            set.lastUnlocked = ""
            for g in 1...4 { set.gradeUnlocked[g] = 0; set.gradeTotal[g] = 0 }
            for item in set.items {
                if item.grade >= 1 && item.grade <= 4 {
                    set.gradeTotal[item.grade] += 1
                    if item.unlocked { set.gradeUnlocked[item.grade] += 1 }
                }
                if item.unlocked {
                    set.unlocked += 1
                    if !item.unlockTime.isEmpty && item.unlockTime > set.lastUnlocked {
                        set.lastUnlocked = item.unlockTime
                    }
                }
            }
            set.items.sort { a, b in
                let ga = a.grade == 0 ? 9 : a.grade
                let gb = b.grade == 0 ? 9 : b.grade
                if ga != gb { return ga < gb }
                return compareNumeric(a.id, b.id) < 0
            }
        }
        if set.total > 0 {
            set.progress = Int((Double(set.unlocked) * 100.0 / Double(set.total)).rounded())
        }
    }

    static func recentUnlocks(_ sets: [TrophySet], limit: Int) -> [RecentUnlock] {
        var all: [RecentUnlock] = []
        for set in sets {
            for item in set.items where item.unlocked {
                all.append(RecentUnlock(set: set, item: item))
            }
        }
        let dated = all.filter { $0.hasDate }.sorted { $0.item.unlockTime > $1.item.unlockTime }
        let undated = all.filter { !$0.hasDate }
        let merged = dated + undated
        if limit > 0 && merged.count > limit { return Array(merged.prefix(limit)) }
        return merged
    }

    static func findForTitleId(_ sets: [TrophySet], _ titleId: String) -> TrophySet? {
        if titleId.isEmpty { return nil }
        return sets.first { $0.titleId.caseInsensitiveCompare(titleId) == .orderedSame }
    }

    // MARK: Грейды и время

    static func parseGrade(_ raw: SQLiteDB.Value?, _ zeroBased: Bool) -> Int {
        guard let raw = raw else { return 0 }
        switch raw {
        case .int(let v):
            let n = Int(v)
            if zeroBased && n >= 0 && n <= 3 { return n + 1 }
            if n >= 1 && n <= 4 { return n }
            return 0
        case .real(let d):
            return parseGrade(.int(Int64(d)), zeroBased)
        case .text(let t):
            let s = t.trimmingCharacters(in: .whitespaces).lowercased()
            if s.hasPrefix("plat") || s == "p" { return platinum }
            if s.hasPrefix("gold") || s.hasPrefix("ouro") || s.hasPrefix("зол") || s == "g" { return gold }
            if s.hasPrefix("silv") || s.hasPrefix("prata") || s.hasPrefix("сереб") || s == "s" { return silver }
            if s.hasPrefix("bron") || s.hasPrefix("бронз") || s == "b" { return bronze }
            if let n = Int64(s) { return parseGrade(.int(n), zeroBased) }
            return 0
        }
    }

    /// Секунды/мс/мкс эпохи, тики RTC PS4 (мкс с года 1) и ISO-текст.
    static func formatUnlockTime(_ raw: SQLiteDB.Value?) -> String {
        guard let raw = raw else { return "" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        switch raw {
        case .int, .real:
            let v = raw.int64 ?? 0
            if v <= 0 { return "" }
            var epochMs: Int64
            if v > 10_000_000_000_000_000 { epochMs = v / 1000 - 62_135_596_800_000 }
            else if v > 100_000_000_000_000 { epochMs = v / 1000 }
            else if v > 100_000_000_000 { epochMs = v }
            else if v > 1_000_000_000 { epochMs = v * 1000 }
            else { return "" }
            if epochMs <= 0 { return "" }
            return fmt.string(from: Date(timeIntervalSince1970: Double(epochMs) / 1000.0))
        case .text(let t):
            let s = t.trimmingCharacters(in: .whitespaces)
            if s.isEmpty || s == "0" { return "" }
            if s.allSatisfy({ $0.isNumber }), let n = Int64(s) { return formatUnlockTime(.int(n)) }
            let chars = Array(s)
            if chars.count >= 16, chars[0].isNumber {
                return String(chars[0..<10]) + " " + String(chars[11..<16])
            }
            if chars.count >= 10, chars[0].isNumber { return String(chars[0..<10]) }
            return ""
        }
    }

    /// Первое правдоподобное время получения из всех колонок со временем
    /// (даты вроде 0001-01-01 считаются пустыми).
    static func bestUnlockTime(_ row: Row) -> String {
        var keys = ["time_stamp", "time_unlocked", "unlocked_time", "unlock_time", "earned_time",
                    "date_unlocked", "unlock_timestamp", "unlocked_timestamp", "timestamp",
                    "time_unlock", "unlocktime"]
        for k in row.keys.sorted()
        where (k.contains("time") || k.contains("stamp") || k.contains("date"))
            && !k.contains("sync") && !k.contains("creat") && !k.contains("updat") && !keys.contains(k) {
            keys.append(k)
        }
        for k in keys {
            if let v = row[k] {
                let t = formatUnlockTime(v)
                if isPlausibleTime(t) { return t }
            }
        }
        return ""
    }

    static func isPlausibleTime(_ t: String) -> Bool {
        guard t.count >= 4, let y = Int(t.prefix(4)) else { return false }
        return y >= 2005 && y <= 2100
    }

    // MARK: Утилиты

    private static func readGradeCounts(_ row: Row, _ set: inout TrophySet) {
        let names = ["platinum", "gold", "silver", "bronze"]
        for (i, n) in names.enumerated() {
            let g = i + 1
            let unl = firstLong(row, -1, "unlocked_\(n)_num", "\(n)_unlocked_num", "earned_\(n)_num", "\(n)_earned_num")
            let tot = firstLong(row, -1, "\(n)_num", "total_\(n)_num", "defined_\(n)_num")
            if unl >= 0 { set.gradeUnlocked[g] = Int(unl) }
            if tot >= 0 { set.gradeTotal[g] = Int(tot) }
        }
    }

    static func firstValue(_ row: Row, _ cols: String...) -> SQLiteDB.Value? {
        for c in cols {
            if let v = row[c], !v.string.trimmingCharacters(in: .whitespaces).isEmpty { return v }
        }
        return nil
    }

    static func firstString(_ row: Row, _ cols: String...) -> String {
        for c in cols {
            if let v = row[c] {
                let s = v.string.trimmingCharacters(in: .whitespaces)
                if !s.isEmpty { return s }
            }
        }
        return ""
    }

    static func firstLong(_ row: Row, _ fallback: Int64, _ cols: String...) -> Int64 {
        for c in cols {
            if let v = row[c], !v.string.trimmingCharacters(in: .whitespaces).isEmpty {
                if let n = v.int64 { return n }
            }
        }
        return fallback
    }

    private static func findPattern(_ row: Row, _ pattern: String) -> String {
        for (_, v) in row {
            if case .text(let t) = v, let m = t.regexMatch(pattern) { return m[0] }
        }
        return ""
    }

    private static func isNumeric(_ s: String) -> Bool {
        return !s.isEmpty && s.allSatisfy { $0.isNumber }
    }

    private static func compareNumeric(_ a: String, _ b: String) -> Int {
        if let x = Int(a), let y = Int(b) { return x == y ? 0 : (x < y ? -1 : 1) }
        return a == b ? 0 : (a < b ? -1 : 1)
    }
}

/// Чтение trophy_local.db (копии, скачанной по FTP).
enum TrophyReader {
    static func read(dbURL: URL, userId: String, diag: inout String) throws -> TrophyData.Result {
        let db = try SQLiteDB(path: dbURL.path)
        let tables = db.tables()
        diag += L("таблицы: \(tables.joined(separator: ", "))\n", "tables: \(tables.joined(separator: ", "))\n")
        let titleTable = pickTable(tables, "trophy_title")
        let flagTable = pickTable(tables, "trophy_flag")
        if titleTable == nil && flagTable == nil {
            diag += L("нет таблиц trophy_title/trophy_flag\n", "no trophy_title/trophy_flag tables\n")
            return TrophyData.Result()
        }
        var titleRows: [TrophyData.Row] = []
        var flagRows: [TrophyData.Row] = []
        if let t = titleTable {
            diag += L("\(t) колонки: \(db.columns(of: t).joined(separator: ", "))\n", "\(t) columns: \(db.columns(of: t).joined(separator: ", "))\n")
            titleRows = try db.query("SELECT * FROM \"\(t)\"", maxRows: 30000).rows
            diag += L("\(t): \(titleRows.count) строк\n", "\(t): \(titleRows.count) rows\n")
        }
        if let f = flagTable {
            diag += L("\(f) колонки: \(db.columns(of: f).joined(separator: ", "))\n", "\(f) columns: \(db.columns(of: f).joined(separator: ", "))\n")
            flagRows = try db.query("SELECT * FROM \"\(f)\"", maxRows: 30000).rows
            diag += L("\(f): \(flagRows.count) строк\n", "\(f): \(flagRows.count) rows\n")
            var shown = 0
            for row in flagRows where shown < 3 {
                let tcols = row.keys.sorted().filter { $0.contains("time") || $0.contains("stamp") || $0.contains("date") || $0.contains("unlock") }
                if tcols.isEmpty { continue }
                diag += L("пример: ", "example: ") + tcols.map { "\($0)=\(row[$0]?.string ?? "")" }.joined(separator: " ") + "\n"
                shown += 1
            }
        }
        return TrophyData.build(userId: userId, titleRows: titleRows, flagRows: flagRows)
    }

    private static func pickTable(_ tables: [String], _ needle: String) -> String? {
        var fallback: String? = nil
        for t in tables {
            let l = t.lowercased()
            if l == "tbl_" + needle { return t }
            if l.contains(needle) && !l.contains("entry") { fallback = t }
        }
        return fallback
    }
}
