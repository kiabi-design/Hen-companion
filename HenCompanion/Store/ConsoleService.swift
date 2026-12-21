import Foundation
import UIKit
import ImageIO

/// Синхронная («блокирующая») логика работы с консолью. Вызывается только
/// из фоновых потоков через runBlocking, не трогает UI и главный актор.
enum ConsoleService {

    // MARK: Кэш по размеру+дате (SIZE+MDTM)

    private static func stamp(_ ftp: FtpClient, _ path: String) -> String {
        return "\(ftp.size(path))|\(ftp.mdtm(path))"
    }
    private static func stampKey(_ path: String) -> String { "stamp:" + path }

    private static func stampUnchanged(_ ftp: FtpClient, _ path: String, _ cache: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: cache.path),
              let saved = UserDefaults.standard.string(forKey: stampKey(path)) else { return false }
        let now = stamp(ftp, path)
        if now.hasPrefix("-1|") { return false }
        return saved == now
    }

    private static func saveStamp(_ ftp: FtpClient, _ path: String) {
        UserDefaults.standard.set(stamp(ftp, path), forKey: stampKey(path))
    }

    // MARK: app.db

    static func readAppDb(_ ftp: FtpClient, diag: inout String) -> [String: AppDbReader.Meta] {
        let path = "/system_data/priv/mms/app.db"
        let dir = Paths.dir(Paths.caches, "db")
        let cache = dir.appendingPathComponent("app.db")
        do {
            if stampUnchanged(ftp, path, cache) && SQLiteDB.looksLikeSqlite(cache) {
                diag += L("app.db: локальный кэш (размер/дата те же)\n", "app.db: local cache (same size/date)\n")
                return AppDbReader.read(dbURL: cache, diag: &diag)
            }
            let tmp = dir.appendingPathComponent("app.db.tmp")
            let bytes = try ftp.downloadToFile(path, dest: tmp)
            if bytes <= 0 || !SQLiteDB.looksLikeSqlite(tmp) {
                diag += L("app.db: не похоже на SQLite (\(bytes) Б)\n", "app.db: does not look like SQLite (\(bytes) B)\n")
                try? FileManager.default.removeItem(at: tmp)
                return [:]
            }
            let meta = AppDbReader.read(dbURL: tmp, diag: &diag)
            try? FileManager.default.removeItem(at: cache)
            try? FileManager.default.moveItem(at: tmp, to: cache)
            saveStamp(ftp, path)
            return meta
        } catch {
            diag += "app.db: \(shortError(error))\n"
            return [:]
        }
    }

    // MARK: Версии и SFO

    static func normalizeVersion(_ v: String) -> String {
        var n = v.trimmingCharacters(in: .whitespaces)
        if n.hasPrefix("v") || n.hasPrefix("V") { n.removeFirst() }
        if let m = n.regexMatch("^0*(\\d+)\\.(\\d+)$"), m.count >= 3 { return m[1] + "." + m[2] }
        return n
    }

    static func isGenericVersion(_ v: String) -> Bool {
        let n = normalizeVersion(v)
        return n.isEmpty || n == "1.00" || n == "1.0" || n == "0.00" || n == "0.0"
    }

    static func readPatchVersion(_ ftp: FtpClient, _ id: String) -> String {
        let paths = ["/user/patch/\(id)/sce_sys/param.sfo", "/user/patch/\(id)/param.sfo",
                     "/system_data/priv/appmeta/\(id)/patch/param.sfo",
                     "/mnt/ext0/user/patch/\(id)/sce_sys/param.sfo", "/mnt/ext0/user/patch/\(id)/param.sfo"]
        for p in paths {
            if let d = try? ftp.download(p, maxBytes: 512 * 1024) {
                let map = SfoParser.parse(d)
                for k in ["APP_VER", "APP_VERSION"] {
                    if let v = map[k], !v.trimmingCharacters(in: .whitespaces).isEmpty {
                        return v.trimmingCharacters(in: .whitespaces)
                    }
                }
            }
        }
        return ""
    }

    private static func sfoTitle(_ map: [String: String]) -> String {
        // TITLE_01 = en, TITLE_00 = ja; русского кода нет — берём en, затем общий TITLE.
        for k in ["TITLE_01", "TITLE"] {
            if let v = map[k], !v.trimmingCharacters(in: .whitespaces).isEmpty { return v.trimmingCharacters(in: .whitespaces) }
        }
        for (k, v) in map where k.regexTest("^TITLE_[0-9]{2}$") && !v.trimmingCharacters(in: .whitespaces).isEmpty {
            return v.trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    /// (имя, категория, версия)
    static func readTitleSfo(_ ftp: FtpClient, _ id: String) -> (String, String, String) {
        let paths = ["/user/appmeta/\(id)/param.sfo", "/system_data/priv/appmeta/\(id)/param.sfo",
                     "/user/app/\(id)/sce_sys/param.sfo"]
        var name = "", cat = "", ver = ""
        for p in paths {
            guard let d = try? ftp.download(p, maxBytes: 512 * 1024) else { continue }
            let map = SfoParser.parse(d)
            if name.isEmpty { name = sfoTitle(map) }
            if cat.isEmpty, let c = map["CATEGORY"] { cat = c.trimmingCharacters(in: .whitespaces) }
            if ver.isEmpty {
                for k in ["APP_VER", "APP_VERSION"] {
                    if let v = map[k], !v.trimmingCharacters(in: .whitespaces).isEmpty {
                        ver = v.trimmingCharacters(in: .whitespaces); break
                    }
                }
            }
            if !name.isEmpty && !cat.isEmpty && !ver.isEmpty { break }
        }
        return (name, cat, ver)
    }

    /// (имя, версия) из param.json
    static func readTitleJson(_ ftp: FtpClient, _ id: String) -> (String, String) {
        let paths = ["/user/appmeta/\(id)/param.json", "/system_data/priv/appmeta/\(id)/param.json"]
        for p in paths {
            guard let d = try? ftp.download(p, maxBytes: 512 * 1024),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            var name = ""
            if let loc = o["localizedParameters"] as? [String: Any] {
                let def = (loc["defaultLanguage"] as? String) ?? "en-US"
                if let e = loc[def] as? [String: Any], let n = e["titleName"] as? String { name = n }
                if name.isEmpty {
                    for (k, v) in loc where k != "defaultLanguage" {
                        if let e = v as? [String: Any], let n = e["titleName"] as? String, !n.isEmpty { name = n; break }
                    }
                }
            }
            let ver = (o["appVersion"] as? String) ?? ""
            if !name.isEmpty || !ver.isEmpty { return (name, ver) }
        }
        return ("", "")
    }

    static func isAppCategory(_ id: String, _ category: String, _ name: String) -> Bool {
        let upperId = id.uppercased()
        let appPrefixes = ["PSBX", "LSOI", "EHP", "APOL", "BREW", "CHTM", "NPXS", "PKGI", "HBRE", "ITEM",
                           "ORBIS", "REACT", "DEBUG", "PS4X", "GOLD", "WEBR", "FTP"]
        for p in appPrefixes where upperId.hasPrefix(p) { return true }
        if upperId == "CUSA01015" { return true }
        let n = name.lowercased()
        let appNames = ["youtube", "netflix", "spotify", "twitch", "disney+", "hbo max", "prime video",
                        "crunchyroll", "cloud gaming", "plugin installer", "ehpit", "pkg store", "homebrew",
                        "apollo", "cheats", "file manager", "media player", "web browser", "store installer",
                        "theme installer", "save mounter", "ftp server"]
        for a in appNames where n.contains(a) { return true }
        if n.hasSuffix(" store") || n.contains(" store ") { return true }
        let cat = category.trimmingCharacters(in: .whitespaces).lowercased()
        if cat == "gd" || cat == "bd" { return false }
        if !cat.isEmpty { return true }
        return !upperId.hasPrefix("CUSA")
    }

    // MARK: Размеры

    private static func remotePkgSize(_ ftp: FtpClient, _ dir: String, _ file: String) -> Int64 {
        var fromList: Int64 = -1
        if let entries = try? ftp.listEntries(dir) {
            for e in entries where !e.directory && e.name.lowercased() == file.lowercased() && e.size > fromList {
                fromList = e.size
            }
        }
        let fromSize = ftp.size(dir + "/" + file)
        return max(fromList, fromSize)
    }

    private static func measureDlc(_ ftp: FtpClient, _ id: String) -> (Int64, Int) {
        var total: Int64 = 0
        var count = 0
        for root in ["/user/addcont/\(id)", "/mnt/ext0/user/addcont/\(id)"] {
            guard let entries = try? ftp.listEntries(root) else { continue }
            for e in entries where e.directory || e.link {
                let s = remotePkgSize(ftp, root + "/" + e.name, "ac.pkg")
                if s > 0 { total += s; count += 1 }
            }
        }
        return (total, count)
    }

    private static func normalizeDbSize(_ raw: Int64, _ measured: Int64) -> Int64 {
        if raw <= 0 { return -1 }
        let cap: Int64 = 130 * 1024 * 1024 * 1024
        var candidates: [Int64] = [raw]
        if raw <= 2_000_000_000 { candidates.append(raw * 1024) }
        var best: Int64 = -1
        var bestScore = Double.greatestFiniteMagnitude
        for cand in candidates {
            if cand <= 0 || cand > cap { continue }
            if measured > 0 {
                if Double(cand) < Double(measured) * 0.9 { continue }
                if Double(cand) > Double(measured) * 1.35 { continue }
                let score = abs(log(Double(cand) / Double(measured)))
                if score < bestScore { bestScore = score; best = cand }
            } else if best < 0 {
                best = cand
            }
        }
        return best
    }

    private static func measureSizes(_ ftp: FtpClient, _ g: inout GameTitle, patchIds: Set<String>,
                                     addcontIds: Set<String>, meta: AppDbReader.Meta?) {
        var base = remotePkgSize(ftp, "/user/app/\(g.id)", "app.pkg")
        if base <= 0 { base = remotePkgSize(ftp, "/mnt/ext0/user/app/\(g.id)", "app.pkg") }
        g.sizeBytes = base
        var patch = remotePkgSize(ftp, "/user/patch/\(g.id)", "patch.pkg")
        if patch <= 0 { patch = remotePkgSize(ftp, "/mnt/ext0/user/patch/\(g.id)", "patch.pkg") }
        g.patchSizeBytes = patch > 0 ? patch : (patchIds.contains(g.id) ? -1 : 0)
        if addcontIds.contains(g.id) {
            let d = measureDlc(ftp, g.id)
            g.dlcSizeBytes = d.0
            g.dlcCount = d.1
        } else {
            g.dlcSizeBytes = 0
            g.dlcCount = 0
        }
        g.dbSizeBytes = meta == nil ? -1 : normalizeDbSize(meta!.contentSizeRaw, g.measuredSize)
        g.sizeVersion = (base > 0 || g.dbSizeBytes > 0) ? 2 : 0
    }

    // MARK: Обложки

    static func coverURL(_ id: String) -> URL {
        Paths.dir(Paths.support, "covers").appendingPathComponent("\(id).png")
    }

    @discardableResult
    static func fetchCover(_ ftp: FtpClient, _ id: String) -> Bool {
        let dest = coverURL(id)
        if FileManager.default.fileExists(atPath: dest.path) { return true }
        let paths = ["/user/appmeta/\(id)/icon0.png", "/user/app/\(id)/sce_sys/icon0.png",
                     "/system_data/priv/appmeta/\(id)/icon0.png", "/user/patch/\(id)/sce_sys/icon0.png"]
        for p in paths {
            if let d = try? ftp.download(p, maxBytes: 4 * 1024 * 1024), UIImage(data: d) != nil {
                try? d.write(to: dest)
                return true
            }
        }
        return false
    }

    // MARK: Библиотека

    struct LibraryResult {
        var games: [GameTitle]
        var diag: String
    }

    static func loadLibrary(ip: String, cached: [GameTitle], force: Bool,
                            progress: @escaping (Int, Int) -> Void) throws -> LibraryResult {
        var diag = ""
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }

        let cachedById = Dictionary(cached.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var ids: [String] = []
        func addIds(_ root: String) {
            do {
                let names = try ftp.listNames(root)
                diag += L("LIST \(root): \(names.count) записей\n", "LIST \(root): \(names.count) entries\n")
                for n in names where n.regexTest("^[A-Z]{4}[0-9]{5}$") && !ids.contains(n) { ids.append(n) }
            } catch {
                diag += L("LIST \(root): ОШИБКА \(shortError(error))\n", "LIST \(root): ERROR \(shortError(error))\n")
            }
        }
        addIds("/user/app")
        addIds("/mnt/ext0/user/app")
        if ids.isEmpty { addIds("/user/appmeta") }
        diag += L("тайтлов найдено: \(ids.count)\n", "titles found: \(ids.count)\n")

        let appDb = readAppDb(ftp, diag: &diag)

        // Лицензионные и прочие тайтлы, у которых нет папки в /user/app
        // (удалённые данные, внешний диск, установка до взлома): берём из appmeta и app.db.
        let installedIds = Set(ids)
        addIds("/user/appmeta")
        for k in appDb.keys.sorted() where k.regexTest("^[A-Z]{4}[0-9]{5}$") && !ids.contains(k) {
            let c = (appDb[k]?.category ?? "").lowercased()
            if c == "ac" || c == "gp" { continue }
            ids.append(k)
        }
        diag += L("после объединения с appmeta и app.db: \(ids.count) (из них без папки в /user/app: \(ids.count - installedIds.count))\n", "after merging with appmeta and app.db: \(ids.count) (without a folder in /user/app: \(ids.count - installedIds.count))\n")

        var patchIds = Set<String>()
        for root in ["/user/patch", "/mnt/ext0/user/patch"] {
            if let names = try? ftp.listNames(root) {
                for n in names where n.regexTest("^[A-Z]{4}[0-9]{5}$") { patchIds.insert(n) }
            }
        }
        var addcontIds = Set<String>()
        for root in ["/user/addcont", "/mnt/ext0/user/addcont"] {
            if let names = try? ftp.listNames(root) {
                for n in names where n.regexTest("^[A-Z]{4}[0-9]{5}$") { addcontIds.insert(n) }
            }
        }

        var found: [GameTitle] = []
        var done = 0
        for id in ids {
            var g = GameTitle(id: id, name: id)
            g.order = done
            let meta = appDb[id]
            if let c = cachedById[id], !force, c.name != id, !c.category.isEmpty {
                g = c
                g.order = done
                if let m = meta {
                    if !m.name.isEmpty { g.name = m.name }
                    if !m.category.isEmpty { g.category = m.category }
                }
                var patchChanged = false
                if patchIds.contains(id) {
                    let pv = readPatchVersion(ftp, id)
                    if !pv.isEmpty && normalizeVersion(pv) != g.version {
                        g.version = normalizeVersion(pv)
                        patchChanged = true
                    }
                }
                if g.sizeVersion < 2 || patchChanged || g.displaySize <= 0 {
                    measureSizes(ftp, &g, patchIds: patchIds, addcontIds: addcontIds, meta: meta)
                }
                g.isApp = isAppCategory(id, g.category, g.name)
                fetchCover(ftp, id)
            } else {
                if let m = meta {
                    if !m.name.isEmpty { g.name = m.name }
                    if !m.category.isEmpty { g.category = m.category }
                }
                var verCandidate = ""
                var verFromPatch = false
                let patchVer = patchIds.contains(id) ? readPatchVersion(ftp, id) : ""
                if !patchVer.isEmpty { verCandidate = patchVer; verFromPatch = true }
                else if let m = meta, !m.version.isEmpty { verCandidate = m.version }

                let needSfo = g.name == id || g.category.isEmpty || verCandidate.isEmpty || isGenericVersion(verCandidate)
                if needSfo {
                    let sfo = readTitleSfo(ftp, id)
                    if g.name == id && !sfo.0.isEmpty { g.name = sfo.0 }
                    if g.category.isEmpty && !sfo.1.isEmpty { g.category = sfo.1 }
                    if !sfo.2.isEmpty && (verCandidate.isEmpty || (isGenericVersion(verCandidate) && !isGenericVersion(sfo.2))) {
                        verCandidate = sfo.2
                        verFromPatch = false
                    }
                }
                if g.name == id || verCandidate.isEmpty || isGenericVersion(verCandidate) {
                    let js = readTitleJson(ftp, id)
                    if g.name == id && !js.0.isEmpty { g.name = js.0 }
                    if !js.1.isEmpty && (verCandidate.isEmpty || (isGenericVersion(verCandidate) && !isGenericVersion(js.1))) {
                        verCandidate = js.1
                        verFromPatch = false
                    }
                }
                if !verCandidate.isEmpty && !(isGenericVersion(verCandidate) && !verFromPatch) {
                    g.version = normalizeVersion(verCandidate)
                } else {
                    g.version = ""
                }
                g.isApp = isAppCategory(id, g.category, g.name)
                fetchCover(ftp, id)
                measureSizes(ftp, &g, patchIds: patchIds, addcontIds: addcontIds, meta: meta)
            }
            g.dbOnly = installedIds.contains(id) ? nil : true
            found.append(g)
            done += 1
            progress(done, ids.count)
        }
        // Повторная попытка для недостающих обложек
        for g in found where !FileManager.default.fileExists(atPath: coverURL(g.id).path) {
            fetchCover(ftp, g.id)
        }
        return LibraryResult(games: found, diag: diag)
    }

    // MARK: Пользователи и трофеи

    static func listUsers(_ ftp: FtpClient) -> [String] {
        var users: [String] = []
        if let names = try? ftp.listNames("/user/home") {
            for n in names where n.regexTest("^[0-9a-fA-F]{8}$") { users.append(n) }
        }
        return users
    }

    private static func tryTrophyPath(_ ftp: FtpClient, _ path: String, _ user: String,
                                      diag: inout String) -> TrophyData.Result? {
        diag += "\(path) -> "
        do {
            let dir = Paths.dir(Paths.caches, "trophies")
            let dest = dir.appendingPathComponent("\(user).db")
            if stampUnchanged(ftp, path, dest) && SQLiteDB.looksLikeSqlite(dest) {
                var schema = ""
                if let cached = try? TrophyReader.read(dbURL: dest, userId: user, diag: &schema), cached.schemaRecognized {
                    diag += L("кэш, \(cached.sets.count) наборов\n", "cache, \(cached.sets.count) sets\n")
                    return cached
                }
            }
            let tmp = dir.appendingPathComponent("\(user).db.tmp")
            let bytes = try ftp.downloadToFile(path, dest: tmp)
            if bytes <= 0 || !SQLiteDB.looksLikeSqlite(tmp) {
                diag += L("скачано \(bytes) Б, не SQLite\n", "downloaded \(bytes) B, not SQLite\n")
                try? FileManager.default.removeItem(at: tmp)
                return nil
            }
            var schema = ""
            let result = try TrophyReader.read(dbURL: tmp, userId: user, diag: &schema)
            diag += L("ок, \(bytes) Б\n\(schema)", "ok, \(bytes) B\n\(schema)")
            if result.schemaRecognized {
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.moveItem(at: tmp, to: dest)
                saveStamp(ftp, path)
            } else {
                diag += L("схема не распознана\n", "schema not recognized\n")
                try? FileManager.default.removeItem(at: tmp)
            }
            return result
        } catch {
            diag += "\(shortError(error))\n"
            return nil
        }
    }

    /// Объединяет наборы нескольких пользователей: трофей считается
    /// полученным, если получен хотя бы у одного (берётся самая свежая дата).
    private static func merge(_ results: [TrophyData.Result]) -> TrophyData.Result {
        var merged: [TrophyData.TrophySet] = []
        func sameSet(_ a: TrophyData.TrophySet, _ b: TrophyData.TrophySet) -> Bool {
            if !a.npCommId.isEmpty && a.npCommId == b.npCommId { return true }
            if !a.titleId.isEmpty && a.titleId == b.titleId { return true }
            return a.name == b.name && !a.name.isEmpty
        }
        for r in results {
            for s in r.sets {
                if let idx = merged.firstIndex(where: { sameSet($0, s) }) {
                    var m = merged[idx]
                    if m.items.isEmpty { m.items = s.items }
                    else {
                        for it in s.items {
                            if let j = m.items.firstIndex(where: { $0.id == it.id && $0.name == it.name }) {
                                if it.unlocked {
                                    m.items[j].unlocked = true
                                    if it.unlockTime > m.items[j].unlockTime { m.items[j].unlockTime = it.unlockTime }
                                }
                            } else { m.items.append(it) }
                        }
                    }
                    if m.items.isEmpty {
                        m.unlocked = max(m.unlocked, s.unlocked)
                        m.total = max(m.total, s.total)
                    }
                    if m.titleId.isEmpty { m.titleId = s.titleId }
                    if m.npCommId.isEmpty { m.npCommId = s.npCommId }
                    TrophyData.recompute(&m)
                    merged[idx] = m
                } else {
                    merged.append(s)
                }
            }
        }
        var out = TrophyData.Result()
        for s in merged {
            out.sets.append(s)
            out.totalUnlocked += s.unlocked
            out.totalTrophies += s.total
            for g in 1...4 { out.gradeUnlocked[g] += s.gradeUnlocked[g]; out.gradeTotal[g] += s.gradeTotal[g] }
        }
        out.sets.sort { a, b in
            if a.progress != b.progress { return a.progress > b.progress }
            if a.unlocked != b.unlocked { return a.unlocked > b.unlocked }
            return a.name.lowercased() < b.name.lowercased()
        }
        out.schemaRecognized = !out.sets.isEmpty
        return out
    }

    static func loadTrophies(ip: String) throws -> (TrophyData.Result, String) {
        var diag = ""
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }
        let users = listUsers(ftp)
        diag += L("пользователей: \(users.count)\n", "users: \(users.count)\n")
        var results: [TrophyData.Result] = []
        for user in users {
            let paths = ["/user/home/\(user)/trophy/db/trophy_local.db",
                         "/user/home/\(user)/trophy/db/trophy.db",
                         "/user/home/\(user)/trophy/trophy_local.db"]
            for p in paths {
                if let r = tryTrophyPath(ftp, p, user, diag: &diag), r.schemaRecognized {
                    results.append(r)
                    break
                }
            }
        }
        if results.isEmpty {
            if let r = tryTrophyPath(ftp, "/user/trophy/db/trophy_local.db", "global", diag: &diag), r.schemaRecognized {
                results.append(r)
            }
        }
        return (merge(results), diag)
    }

    // MARK: Захваты

    private static func collectCaptures(_ ftp: FtpClient, _ dir: String, _ found: inout [Capture],
                                        _ seen: inout Set<String>, _ visited: inout Set<String>,
                                        _ scanned: inout Int, depth: Int) {
        if depth > 10 || found.count >= 1000 || scanned >= 600 { return }
        if !visited.insert(dir.lowercased()).inserted { return }
        guard let entries = try? ftp.listEntries(dir) else { return }
        scanned += 1
        let photoExt = ["jpg", "jpeg", "png", "bmp", "webp", "jxr"]
        let videoExt = ["mp4", "mov", "m4v", "webm", "mkv", "avi", "ts", "3gp"]
        for e in entries {
            let path = dir + "/" + e.name
            let lower = e.name.lowercased()
            let ext = (lower as NSString).pathExtension
            var photo = photoExt.contains(ext)
            var video = videoExt.contains(ext)
            if !photo && !video {
                if lower.hasPrefix("screenshot") || lower.hasPrefix("share_") { photo = true }
                else if lower.hasPrefix("recording") || lower.hasPrefix("video_") { video = true }
            }
            if (e.directory || e.link) && !photo && !video {
                collectCaptures(ftp, path, &found, &seen, &visited, &scanned, depth: depth + 1)
                continue
            }
            if !photo && !video { continue }
            if !seen.insert(path.lowercased()).inserted { continue }
            var gameId = ""
            if let m = path.regexMatch("[A-Z]{4}[0-9]{5}") { gameId = m[0] }
            found.append(Capture(remotePath: path, name: e.name, size: e.size, video: video,
                                 dateLabel: e.dateLabel, gameId: gameId))
        }
    }

    static func scanCaptures(ip: String) throws -> [Capture] {
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }
        var found: [Capture] = []
        var seen = Set<String>()
        var visited = Set<String>()
        var scanned = 0
        var roots = ["/user/av_contents/photo", "/user/av_contents/video",
                     "/mnt/ext0/user/av_contents/photo", "/mnt/ext0/user/av_contents/video"]
        for r in roots {
            collectCaptures(ftp, r, &found, &seen, &visited, &scanned, depth: 0)
        }
        if found.isEmpty {
            roots = ["/user/av_contents/content_tmp", "/user/trophy/screenshots", "/user/screenshots",
                     "/user/captures", "/user/capture"]
            for user in listUsers(ftp) {
                roots.append("/user/home/\(user)/trophy/screenshots")
            }
            for r in roots {
                collectCaptures(ftp, r, &found, &seen, &visited, &scanned, depth: 0)
            }
        }
        found.sort { a, b in
            let da = a.date ?? .distantPast, db = b.date ?? .distantPast
            if da != db { return da > db }
            return a.name > b.name
        }
        return found
    }

    static func thumbURL(_ c: Capture) -> URL {
        let key = c.remotePath.utf8.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
        return Paths.dir(Paths.caches, "thumbs").appendingPathComponent("\(key).jpg")
    }

    static func makeThumbnail(_ data: Data, maxPixel: Int = 480) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.8)
    }

    static func fetchThumb(ip: String, capture c: Capture) -> Data? {
        let dest = thumbURL(c)
        if let d = try? Data(contentsOf: dest) { return d }
        if c.video { return nil }
        let ftp = FtpClient(host: ip)
        do {
            try ftp.connect()
            defer { ftp.close() }
            let data = try ftp.download(c.remotePath, maxBytes: 16 * 1024 * 1024)
            if let t = makeThumbnail(data) {
                try? t.write(to: dest)
                return t
            }
        } catch {}
        return nil
    }

    static func downloadCapture(ip: String, capture c: Capture,
                                progress: @escaping (Int64, Int64) -> Void,
                                isCancelled: @escaping () -> Bool) throws -> URL {
        let dir = Paths.dir(Paths.caches, "captures")
        let dest = dir.appendingPathComponent(c.name)
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }
        try ftp.downloadToFile(c.remotePath, dest: dest, progress: progress, isCancelled: isCancelled)
        return dest
    }

    // MARK: Моды / плагины / читы

    private static let iniPath = "/data/GoldHEN/plugins.ini"

    private static func scanModDir(_ ftp: FtpClient, kind: String, dir: String, depth: Int, out: inout [ModItem]) {
        if depth > 4 || out.count > 3000 { return }
        guard let entries = try? ftp.listEntries(dir) else { return }
        for e in entries {
            let path = dir + "/" + e.name
            if e.directory {
                // settings — служебные файлы патчей, не моды.
                if e.name.lowercased() != "settings" {
                    scanModDir(ftp, kind: kind, dir: path, depth: depth + 1, out: &out)
                }
                continue
            }
            var item = ModItem(kind: kind, name: e.name, path: path, size: e.size, enabled: true, titleId: "")
            item.enabled = !item.isRenamedOff
            if let m = e.name.uppercased().regexMatch("[A-Z]{4}[0-9]{5}") { item.titleId = m[0] }
            switch kind {
            case "plugins": if item.format != "prx" { continue }
            case "cheats": if !["json", "shn", "mc4"].contains(item.format) || item.titleId.isEmpty { continue }
            default: if !["json", "xml"].contains(item.format) { continue }
            }
            out.append(item)
        }
    }

    /// nil — файла нет. Ошибка чтения не выдаётся за пустой файл, чтобы не затереть настройки.
    private static func readPluginsIni(_ ftp: FtpClient) throws -> String? {
        guard let entry = try ftp.listEntries("/data/GoldHEN").first(where: { $0.name == "plugins.ini" }) else { return nil }
        let data = try ftp.download(iniPath, maxBytes: 1024 * 1024)
        guard data.count == Int(entry.size), let text = String(data: data, encoding: .utf8) else {
            throw NetError(L("Не удалось прочитать plugins.ini целиком", "Could not read plugins.ini completely"))
        }
        return text
    }

    static func scanMods(ip: String) throws -> [ModItem] {
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }
        let ini = try readPluginsIni(ftp) ?? ""
        let roots: [(String, String)] = [
            ("plugins", "/data/GoldHEN/plugins"),
            ("cheats", "/data/GoldHEN/cheats"),
            ("patches", "/data/GoldHEN/patches"), ("patches", "/data/GoldHEN/mods")
        ]
        var items: [ModItem] = []
        for r in roots {
            scanModDir(ftp, kind: r.0, dir: r.1, depth: 0, out: &items)
        }
        for i in items.indices where items[i].kind == "plugins" {
            items[i].scopes = PluginsIni.scopes(ini, file: items[i].fileName)
            items[i].enabled = !items[i].isRenamedOff && !items[i].scopes.isEmpty
        }
        return items
    }

    /// Плагины переключаются в plugins.ini (с копией .bak), остальное — переименованием в .disabled.
    static func setModEnabled(ip: String, item: ModItem, enabled: Bool,
                              game: String? = nil, allGames: [String] = []) throws {
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }
        var newPath = item.path
        if enabled && item.isRenamedOff {
            newPath = (item.path as NSString).deletingLastPathComponent + "/" + item.fileName
        } else if !enabled && item.kind != "plugins" && !item.isRenamedOff {
            newPath = item.path + ".disabled"
        }
        if newPath != item.path {
            let code = try ftp.rename(from: item.path, to: newPath)
            if code >= 400 { throw NetError(L("Консоль отклонила переименование (код \(code))", "The console rejected the rename (code \(code))")) }
        }
        guard item.kind == "plugins" else { return }
        let old = try readPluginsIni(ftp)
        let text = try PluginsIni.set(old ?? "", file: item.fileName, path: newPath, enabled: enabled,
                                      game: game, allGames: allGames)
        if text == (old ?? "") { return }
        if let o = old { try ftp.upload(remotePath: iniPath + ".bak", data: Data(o.utf8)) }
        try ftp.upload(remotePath: iniPath, data: Data(text.utf8))
    }

    /// Названия читов внутри файла. nil — формат зашифрован (mc4) или не разобран.
    static func cheatNames(ip: String, item: ModItem) throws -> [String]? {
        if item.format == "mc4" { return nil }
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }
        let data = try ftp.download(item.path, maxBytes: 2 * 1024 * 1024)
        if item.format == "json" {
            guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let mods = j["mods"] as? [[String: Any]] else { return nil }
            return mods.compactMap { $0["name"] as? String }
        }
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8) ?? String(data: data, encoding: .isoLatin1),
              let re = try? NSRegularExpression(pattern: "<Cheat\\s[^>]*?Text=\"([^\"]*)\"") else { return nil }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    // MARK: Резервные копии сохранений

    static func backupSaves(ip: String, titleId: String?, progress: @escaping (String) -> Void) throws -> (URL, Int) {
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd_HHmmss"
        let root = Paths.dir(Paths.documents, "Backups").appendingPathComponent(stamp.string(from: Date()), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var count = 0
        func walk(_ remote: String, _ local: URL, depth: Int) {
            if depth > 5 { return }
            guard let entries = try? ftp.listEntries(remote) else { return }
            for e in entries {
                let r = remote + "/" + e.name
                let l = local.appendingPathComponent(e.name)
                if e.directory {
                    try? FileManager.default.createDirectory(at: l, withIntermediateDirectories: true)
                    walk(r, l, depth: depth + 1)
                } else if e.size < 512 * 1024 * 1024 {
                    progress(e.name)
                    if (try? ftp.downloadToFile(r, dest: l)) != nil { count += 1 }
                }
            }
        }
        for user in listUsers(ftp) {
            let base = "/user/home/\(user)/savedata"
            guard let titles = try? ftp.listNames(base) else { continue }
            for t in titles where titleId == nil || t == titleId! {
                let local = root.appendingPathComponent(user).appendingPathComponent(t)
                try? FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
                walk(base + "/" + t, local, depth: 0)
            }
        }
        return (root, count)
    }

    // MARK: FTP-проводник

    static func listDirectory(ip: String, path: String) throws -> [FileNode] {
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }
        let entries = try ftp.listEntries(path)
        return entries.map {
            FileNode(name: $0.name, path: joinPath(path, $0.name), directory: $0.directory, link: $0.link,
                     size: $0.size, dateLabel: $0.dateLabel)
        }.sorted { a, b in
            if a.directory != b.directory { return a.directory && !b.directory }
            return a.name.lowercased() < b.name.lowercased()
        }
    }

    // MARK: Установка .pkg

    /// Файл на консоль через FTP в /data/pkg.
    static func uploadPkg(ip: String, file: URL, name: String,
                          progress: @escaping (Int64, Int64) -> Void,
                          isCancelled: @escaping () -> Bool) throws {
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }
        try ftp.mkdirs("/data/pkg")
        try ftp.upload(remotePath: "/data/pkg/\(name)", from: file, progress: progress, isCancelled: isCancelled)
    }

    /// Запрос к Remote Package Installer (порт 12800). nil — нет ответа.
    static func rpi(ip: String, path: String, json: String) -> String? {
        guard let sock = try? TCPSocket(host: ip, port: 12800, connectTimeout: 4, readTimeout: 15) else { return nil }
        defer { sock.close() }
        let req = "POST \(path) HTTP/1.0\r\nHost: \(ip)\r\nContent-Type: application/json\r\nContent-Length: \(json.utf8.count)\r\n\r\n\(json)"
        guard (try? sock.writeString(req)) != nil, let data = try? sock.readAll(limit: 1_000_000), !data.isEmpty else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.components(separatedBy: "\r\n\r\n").last ?? text
    }

    /// Числа RPI пишет и в hex (0x...), поэтому это не настоящий JSON.
    static func rpiNumber(_ body: String, _ key: String) -> Int64? {
        guard let m = body.regexMatch("\"\(key)\"\\s*:\\s*(0x[0-9A-Fa-f]+|-?[0-9]+)"), m.count > 1 else { return nil }
        if m[1].hasPrefix("0x") { return Int64(m[1].dropFirst(2), radix: 16) }
        return Int64(m[1])
    }

    static func rpiSucceeded(_ body: String) -> Bool {
        body.regexMatch("\"status\"\\s*:\\s*\"success\"") != nil
    }

    // MARK: Диагностика FTP

    static func diagnoseFtp(ip: String) -> String {
        var out = ""
        func fresh() throws -> FtpClient {
            let f = FtpClient(host: ip)
            try f.connect()
            return f
        }
        do {
            let f = try fresh()
            out += L("Подключение: OK · \(f.connectMs) мс\nБаннер: \(f.banner)\n", "Connection: OK · \(f.connectMs) ms\nBanner: \(f.banner)\n")
            for cmd in ["SYST", "PWD", "FEAT"] {
                let r = (try? f.rawCommand(cmd)) ?? L("нет ответа", "no reply")
                out += "\(cmd): \(r.replacingOccurrences(of: "\n", with: " | "))\n"
            }
            out += "SIZE app.db: \(f.size("/system_data/priv/mms/app.db"))\n"
            f.close()
        } catch {
            return L("Подключение: ОШИБКА \(shortError(error))\n", "Connection: ERROR \(shortError(error))\n")
        }
        for path in ["/", "/user", "/user/app", "/user/appmeta", "/mnt/ext0/user/app", "/user/home", "/system_data/priv/mms"] {
            do {
                let f = try fresh()
                defer { f.close() }
                let lines = try f.listRaw(path)
                out += L("\nLIST \(path): \(lines.count) строк\n", "\nLIST \(path): \(lines.count) lines\n")
                for l in lines.prefix(4) { out += "  \(l)\n" }
                let names = lines.compactMap { FtpClient.parseListName($0) }
                out += L("  разобрано имён: \(names.count), например: \(names.prefix(3).joined(separator: ", "))\n", "  names parsed: \(names.count), for example: \(names.prefix(3).joined(separator: ", "))\n")
            } catch {
                out += L("\nLIST \(path): ОШИБКА \(shortError(error))\n", "\nLIST \(path): ERROR \(shortError(error))\n")
            }
        }
        return out
    }

    // MARK: Payload-файлы

    static func scanPayloads(ip: String) throws -> [PayloadFile] {
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }
        var out: [PayloadFile] = []
        var seen = Set<String>()
        let exts = ["bin", "elf"]
        func walk(_ dir: String, depth: Int) {
            guard depth <= 2, let entries = try? ftp.listEntries(dir) else { return }
            for e in entries {
                let path = dir + "/" + e.name
                if e.directory {
                    walk(path, depth: depth + 1)
                } else if exts.contains((e.name.lowercased() as NSString).pathExtension),
                          e.size > 0, e.size <= 32 * 1024 * 1024, seen.insert(path).inserted {
                    out.append(PayloadFile(name: e.name, path: path, size: e.size, remote: true))
                }
            }
        }
        // /user/data — та же папка, что и /data, поэтому её не сканируем.
        for root in ["/data/GoldHEN/payloads", "/data/payloads", "/data/etaHEN/payloads"] {
            walk(root, depth: 0)
        }
        // Один и тот же файл (имя + размер) показываем один раз.
        var keys = Set<String>()
        let unique = out.filter { keys.insert($0.name.lowercased() + "|\($0.size)").inserted }
        return unique.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    static func fetchRemotePayload(ip: String, path: String) throws -> Data {
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }
        return try ftp.download(path, maxBytes: 32 * 1024 * 1024)
    }
}
