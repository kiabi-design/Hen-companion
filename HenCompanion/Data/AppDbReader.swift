import Foundation

/// Чтение копии app.db (/system_data/priv/mms/app.db) только для чтения.
enum AppDbReader {
    struct Meta {
        var name = ""
        var category = ""
        var version = ""
        var packageVersion = ""
        var contentSizeRaw: Int64 = -1
    }

    static func read(dbURL: URL, diag: inout String) -> [String: Meta] {
        var out: [String: Meta] = [:]
        do {
            let db = try SQLiteDB(path: dbURL.path)
            for table in db.tables() {
                let lower = table.lowercased()
                do {
                    if lower.hasPrefix("tbl_appbrowse") || lower == "tbl_contentinfo" {
                        try readBrowse(db, table, &out)
                    } else if lower == "tbl_appinfo" {
                        try readInfo(db, table, &out)
                    }
                } catch {
                    diag += "app.db \(table): \(shortError(error))\n"
                }
            }
            diag += L("app.db: \(out.count) тайтл(ов) с метаданными\n", "app.db: \(out.count) title(s) with metadata\n")
        } catch {
            diag += "app.db: \(shortError(error))\n"
        }
        return out
    }

    private static func find(_ cols: [String], _ wanted: String...) -> String? {
        for w in wanted where cols.contains(w) { return w }
        return nil
    }

    private static func str(_ row: SQLiteDB.Row, _ col: String?) -> String {
        guard let c = col, let v = row[c] else { return "" }
        return v.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func readBrowse(_ db: SQLiteDB, _ table: String, _ out: inout [String: Meta]) throws {
        let r = try db.query("SELECT * FROM \"\(table)\"")
        let cols = r.columns
        guard let idC = find(cols, "titleid", "title_id") else { return }
        let nameC = find(cols, "titlename", "title_name", "name")
        let catC = find(cols, "category")
        let verC = find(cols, "appver", "app_ver", "appversion", "app_version")
        let pkgC = find(cols, "version", "contentversion", "content_version")
        let sizeC = find(cols, "contentsize", "content_size", "size", "totalsize", "total_size")
        for row in r.rows {
            let id = str(row, idC)
            if id.isEmpty { continue }
            var m = out[id] ?? Meta()
            let name = str(row, nameC)
            if !name.isEmpty && name != id { m.name = name }
            let cat = str(row, catC)
            if !cat.isEmpty { m.category = cat }
            let ver = str(row, verC)
            if !ver.isEmpty { m.version = ver }
            let pkg = str(row, pkgC)
            if !pkg.isEmpty { m.packageVersion = pkg }
            if let sc = sizeC, let v = row[sc]?.int64, v > m.contentSizeRaw { m.contentSizeRaw = v }
            out[id] = m
        }
    }

    private static func readInfo(_ db: SQLiteDB, _ table: String, _ out: inout [String: Meta]) throws {
        let r = try db.query("SELECT * FROM \"\(table)\"")
        let cols = r.columns
        guard let idC = find(cols, "titleid", "title_id"),
              let keyC = find(cols, "key"),
              let valC = find(cols, "val", "value") else { return }
        var titleScore: [String: Int] = [:]
        for row in r.rows {
            let id = str(row, idC)
            let key = str(row, keyC).uppercased()
            let val = str(row, valC)
            if id.isEmpty || val.isEmpty { continue }
            var m = out[id] ?? Meta()
            if key == "CATEGORY" {
                m.category = val
            } else if key == "APP_VER" || key == "APP_VERSION" {
                m.version = val
            } else if key == "VERSION" || key == "CONTENT_VERSION" {
                m.packageVersion = val
            } else if ["CONTENTSIZE", "CONTENT_SIZE", "SIZE", "_SIZE", "TOTALSIZE", "TOTAL_SIZE"].contains(key) {
                if let size = Int64(val.trimmingCharacters(in: .whitespaces)), size > m.contentSizeRaw {
                    m.contentSizeRaw = size
                }
            } else if key == "TITLE" || key.regexTest("^TITLE_[0-9]{2}$") {
                let score = key == "TITLE" ? 1 : 2
                let prev = titleScore[id]
                if prev == nil || score >= prev! {
                    if val != id { m.name = val }
                    titleScore[id] = score
                }
            }
            out[id] = m
        }
    }
}
