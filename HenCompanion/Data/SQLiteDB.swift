import Foundation
import SQLite3

/// Тонкая обёртка над SQLite (только чтение).
final class SQLiteDB {
    enum Value {
        case int(Int64)
        case real(Double)
        case text(String)

        var string: String {
            switch self {
            case .int(let v): return String(v)
            case .real(let v): return String(v)
            case .text(let v): return v
            }
        }
        var int64: Int64? {
            switch self {
            case .int(let v): return v
            case .real(let v): return Int64(v)
            case .text(let v):
                let t = v.trimmingCharacters(in: .whitespaces)
                return Int64(t) ?? Double(t).map { Int64($0) }
            }
        }
    }

    typealias Row = [String: Value]

    private var db: OpaquePointer?

    init(path: String) throws {
        let rc = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        if rc != SQLITE_OK {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? L("код \(rc)", "code \(rc)")
            if let d = db { sqlite3_close(d) }
            db = nil
            throw NetError("SQLite: \(msg)")
        }
    }

    deinit { if let d = db { sqlite3_close(d) } }

    /// Выполняет запрос; имена колонок приводятся к нижнему регистру.
    func query(_ sql: String, maxRows: Int = 30000) throws -> (columns: [String], rows: [Row]) {
        var stmt: OpaquePointer? = nil
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw NetError("SQLite: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(stmt) }
        let n = Int(sqlite3_column_count(stmt))
        var cols: [String] = []
        for i in 0..<n {
            cols.append(String(cString: sqlite3_column_name(stmt, Int32(i))).lowercased())
        }
        var rows: [Row] = []
        while sqlite3_step(stmt) == SQLITE_ROW && rows.count < maxRows {
            var row: Row = [:]
            for i in 0..<n {
                switch sqlite3_column_type(stmt, Int32(i)) {
                case SQLITE_INTEGER:
                    row[cols[i]] = .int(sqlite3_column_int64(stmt, Int32(i)))
                case SQLITE_FLOAT:
                    row[cols[i]] = .real(sqlite3_column_double(stmt, Int32(i)))
                case SQLITE_TEXT:
                    if let c = sqlite3_column_text(stmt, Int32(i)) {
                        row[cols[i]] = .text(String(cString: c))
                    }
                default:
                    break // NULL и BLOB пропускаем
                }
            }
            rows.append(row)
        }
        return (cols, rows)
    }

    func tables() -> [String] {
        guard let r = try? query("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name") else { return [] }
        return r.rows.compactMap { $0["name"]?.string }.filter { !$0.hasPrefix("sqlite_") }
    }

    func columns(of table: String) -> [String] {
        guard let r = try? query("SELECT * FROM \"\(table)\" LIMIT 0") else { return [] }
        return r.columns
    }

    static func looksLikeSqlite(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 16), d.count >= 15 else { return false }
        return String(decoding: d.prefix(15), as: UTF8.self) == "SQLite format 3"
    }
}
