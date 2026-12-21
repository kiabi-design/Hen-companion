import Foundation

/// Новая версия из релизов GitHub.
struct AppUpdate {
    let version: String
    let page: URL

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// «владелец/репозиторий», подставляется при сборке в GitHub Actions.
    static var repository: String {
        Bundle.main.infoDictionary?["HCRepository"] as? String ?? ""
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        var x = a.split(separator: ".").map { Int($0) ?? 0 }
        var y = b.split(separator: ".").map { Int($0) ?? 0 }
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        return y.lexicographicallyPrecedes(x)
    }
}

extension AppModel {
    /// manual: проверка из настроек — сообщает и об отсутствии обновлений, и об ошибках.
    func checkForUpdate(manual: Bool) async {
        if checkingUpdate { return }
        let repo = AppUpdate.repository
        guard !repo.isEmpty, let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            if manual { showToast(L("Эта сборка собрана не через GitHub Actions: проверка недоступна", "This build was not made with GitHub Actions: update check is unavailable")) }
            return
        }
        checkingUpdate = true
        defer { checkingUpdate = false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 {
                if manual { showToast(L("Релизы не найдены (репозиторий должен быть публичным)", "No releases found (the repository must be public)")) }
                return
            }
            guard code == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  let link = json["html_url"] as? String, let page = URL(string: link) else {
                if manual { showToast(L("GitHub не ответил как ожидалось (код \(code))", "GitHub returned an unexpected response (code \(code))")) }
                return
            }
            let version = tag.lowercased().hasPrefix("v") ? String(tag.dropFirst()) : tag
            if AppUpdate.isNewer(version, than: AppUpdate.currentVersion) {
                availableUpdate = AppUpdate(version: version, page: page)
            } else if manual {
                showToast(L("У вас последняя версия", "You have the latest version"))
            }
        } catch {
            if manual { showToast(L("Не удалось проверить: \(shortError(error))", "Could not check: \(shortError(error))")) }
        }
    }
}
