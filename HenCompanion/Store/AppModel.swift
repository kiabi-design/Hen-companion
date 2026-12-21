import SwiftUI
import UIKit
import UserNotifications

struct PlaySession: Codable {
    var titleId: String
    var start: Date
    var end: Date
}

struct SpeedLine: Identifiable {
    var id = UUID()
    var title: String
    var value: String
}

@MainActor
final class AppModel: ObservableObject {

    // MARK: Настройки
    @Published var ip: String { didSet { UserDefaults.standard.set(ip, forKey: "ip") } }
    @Published var language = AppLanguage.selected {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: AppLanguage.storageKey)
            refreshLocalizedState()
        }
    }
    @Published var themeKind: ThemeKind { didSet { UserDefaults.standard.set(themeKind.rawValue, forKey: "theme") } }
    @Published var manualName: String { didSet { UserDefaults.standard.set(manualName, forKey: "manual_name") } }
    @Published var tempAlertC: Int { didSet { UserDefaults.standard.set(tempAlertC, forKey: "temp_alert") } }
    @Published var notifyEnabled: Bool { didSet { UserDefaults.standard.set(notifyEnabled, forKey: "notify") } }
    @Published var favorites: Set<String> {
        didSet { UserDefaults.standard.set(Array(favorites), forKey: "favorites") }
    }

    var theme: Theme { Theme.make(themeKind) }

    // MARK: Подключение
    @Published var connected = false
    @Published var connecting = false
    @Published var statusText = L("Не подключено", "Not connected")
    @Published var statusIsError = false
    @Published var hen = HenInfo()
    @Published var payload: PayloadClient.Status?
    @Published var lastUpdate: Date?
    @Published var discovering = false
    @Published var discoveryProgress = 0.0
    @Published var foundConsoles: [String] = []
    @Published var showPickConsole = false
    @Published var showManualIP = false
    @Published var toast: String?
    @Published var incomingPkg: IncomingPkg?
    @Published var availableUpdate: AppUpdate?
    @Published var checkingUpdate = false

    // MARK: Payload
    @Published var payloadAsk = false
    @Published var payloadBusy = false
    private var payloadConsent: Bool {
        get { UserDefaults.standard.bool(forKey: "payload_consent") }
        set { UserDefaults.standard.set(newValue, forKey: "payload_consent") }
    }
    private var payloadDeclined: Bool {
        get { UserDefaults.standard.bool(forKey: "payload_declined") }
        set { UserDefaults.standard.set(newValue, forKey: "payload_declined") }
    }
    var hasPayloadConsent: Bool { payloadConsent }

    // MARK: Данные
    @Published var games: [GameTitle] = []
    @Published var libraryLoading = false
    @Published var libraryProgress = 0.0
    @Published var libraryStatus = ""
    @Published var coverVersion = 0

    @Published var trophies = TrophyData.Result()
    @Published var trophiesLoading = false
    @Published var trophyStatus = ""
    @Published var trophiesUpdated: Date?

    @Published var captures: [Capture] = []
    @Published var capturesLoading = false
    @Published var captureStatus = ""

    @Published var mods: [ModItem] = []
    @Published var modsLoading = false
    @Published var modsStatus = ""
    @Published var modsBusy = false

    @Published var log: [LogEntry] = []
    @Published var sessions: [PlaySession] = []

    @Published var backupBusy = false
    @Published var speedRunning = false
    @Published var speedLines: [SpeedLine] = []
    @Published var remotePayloads: [PayloadFile] = []
    @Published var localPayloads: [PayloadFile] = []
    @Published var payloadsLoading = false
    @Published var payloadSending: String?
    @Published var payloadMeta: [String: PayloadMeta] = [:]
    private let iconCache = NSCache<NSString, UIImage>()
    @Published var diagText = ""
    @Published var diagBusy = false

    private var pollTask: Task<Void, Never>?
    private var activeThumbs = 0
    private var discoveryCancelled = Box<Bool>(false)
    private var currentTitle = ""
    private var currentStart = Date()
    private var lastTempAlert = Date.distantPast
    private let thumbCache = NSCache<NSString, UIImage>()

    // MARK: Инициализация
    init() {
        let d = UserDefaults.standard
        ip = d.string(forKey: "ip") ?? ""
        themeKind = ThemeKind(rawValue: d.string(forKey: "theme") ?? "") ?? .ps5
        manualName = d.string(forKey: "manual_name") ?? ""
        tempAlertC = d.object(forKey: "temp_alert") as? Int ?? 80
        notifyEnabled = d.object(forKey: "notify") as? Bool ?? true
        favorites = Set(d.stringArray(forKey: "favorites") ?? [])
        loadLibraryCache()
        loadTrophyCache()
        loadPayloadMeta()
        loadLog()
        loadSessions()
    }

    // MARK: Утилиты
    func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if self.toast == text { self.toast = nil }
        }
    }

    /// Сохранённые тексты статусов не переводятся сами: сбрасываем их при смене языка.
    private func refreshLocalizedState() {
        setStatus(connected ? L("Подключено", "Connected") : L("Не подключено", "Not connected"))
        libraryStatus = ""
        trophyStatus = ""
        captureStatus = ""
        modsStatus = ""
        if !speedRunning { speedLines = [] }
    }

    func setStatus(_ text: String, error: Bool = false) {
        statusText = text
        statusIsError = error
    }

    func addLog(_ tag: String, _ text: String) {
        log.insert(LogEntry(time: Date(), tag: tag, text: text), at: 0)
        if log.count > 300 { log.removeLast(log.count - 300) }
        saveLog()
    }

    private var logURL: URL { Paths.support.appendingPathComponent("log.json") }
    private func saveLog() {
        if let d = try? JSONEncoder().encode(log) { try? d.write(to: logURL) }
    }
    private func loadLog() {
        if let d = try? Data(contentsOf: logURL), let l = try? JSONDecoder().decode([LogEntry].self, from: d) { log = l }
    }

    private var libURL: URL { Paths.support.appendingPathComponent("library.json") }
    private func saveLibraryCache() {
        if let d = try? JSONEncoder().encode(games) { try? d.write(to: libURL) }
    }
    private func loadLibraryCache() {
        if let d = try? Data(contentsOf: libURL), let g = try? JSONDecoder().decode([GameTitle].self, from: d) { games = g }
    }

    private var trophyURL: URL { Paths.support.appendingPathComponent("trophies.json") }
    private func saveTrophyCache() {
        if let d = try? JSONEncoder().encode(trophies) {
            try? d.write(to: trophyURL)
            let now = Date()
            trophiesUpdated = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "trophies_updated")
        }
    }
    private func loadTrophyCache() {
        if let d = try? Data(contentsOf: trophyURL), let r = try? JSONDecoder().decode(TrophyData.Result.self, from: d),
           r.schemaRecognized {
            trophies = r
            let t = UserDefaults.standard.double(forKey: "trophies_updated")
            if t > 0 { trophiesUpdated = Date(timeIntervalSince1970: t) }
        }
    }

    private var sessURL: URL { Paths.support.appendingPathComponent("sessions.json") }
    private func loadSessions() {
        if let d = try? Data(contentsOf: sessURL), let s = try? JSONDecoder().decode([PlaySession].self, from: d) { sessions = s }
    }
    private func saveSessions() {
        if let d = try? JSONEncoder().encode(sessions) { try? d.write(to: sessURL) }
    }

    func monitoredSeconds(_ titleId: String) -> Int64 {
        var total: Double = 0
        for s in sessions where s.titleId == titleId { total += s.end.timeIntervalSince(s.start) }
        if currentTitle == titleId && !currentTitle.isEmpty { total += Date().timeIntervalSince(currentStart) }
        return Int64(total)
    }

    func gameName(_ id: String) -> String {
        if let g = games.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) { return g.name }
        return id
    }

    func game(_ id: String) -> GameTitle? {
        games.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    var displayName: String {
        if !manualName.trimmingCharacters(in: .whitespaces).isEmpty { return manualName }
        if let p = payload, !p.userName.isEmpty { return p.userName }
        return L("Игрок", "Player")
    }

    // MARK: Уведомления
    private func notify(_ title: String, _ body: String) {
        guard notifyEnabled else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: Поиск консоли
    func discover() async {
        if discovering { return }
        discovering = true
        discoveryProgress = 0
        discoveryCancelled = Box<Bool>(false)
        let cancelFlag = discoveryCancelled
        setStatus(L("Ищу PS4 в локальной сети…", "Searching for a PS4 on the local network…"))
        addLog("discover", L("поиск консоли в сети", "searching for a console on the network"))
        let found: [String] = (try? await runBlocking {
            NetworkUtil.discover(isCancelled: { cancelFlag.withLock { $0 } },
                                 progress: { [weak self] d, t in
                guard d % 8 == 0 || d == t else { return }
                Task { @MainActor in self?.discoveryProgress = Double(d) / Double(t) }
            })
        }) ?? []
        discovering = false
        if cancelFlag.withLock({ $0 }) {
            setStatus(L("Поиск отменён", "Search cancelled"))
            return
        }
        if found.isEmpty {
            setStatus(L("Консоль не найдена. Введите IP вручную.", "No console found. Enter the IP manually."), error: true)
            showManualIP = true
        } else if found.count == 1 {
            ip = found[0]
            await connect()
        } else {
            foundConsoles = found
            showPickConsole = true
            setStatus(L("Найдено консолей: \(found.count). Выберите свою.", "Consoles found: \(found.count). Choose yours."))
        }
    }

    func cancelDiscovery() {
        discoveryCancelled.withLock { $0 = true }
    }

    // MARK: Подключение
    func connect() async {
        if connecting { return }
        let target = ip.trimmingCharacters(in: .whitespaces)
        if target.isEmpty { await discover(); return }
        guard NetworkUtil.isValidIPv4(target) else {
            setStatus(L("Неверный IP-адрес", "Invalid IP address"), error: true)
            return
        }
        connecting = true
        setStatus(L("Подключаюсь к \(target)…", "Connecting to \(target)…"))
        do {
            let banner: String = try await runBlocking {
                let f = FtpClient(host: target)
                try f.connect()
                defer { f.close() }
                return f.banner
            }
            ip = target
            hen = HenDetector.fromBanner(banner)
            connected = true
            lastUpdate = Date()
            setStatus(L("Подключено", "Connected") + (hen.badge.isEmpty ? "" : " · \(hen.badge)"))
            addLog("connect", L("подключено \(target) · \(hen.badge) · баннер: \(hen.banner)", "connected \(target) · \(hen.badge) · banner: \(hen.banner)"))
            requestNotificationPermission()
            startPolling()
            await refreshPayload()
            if payload == nil { await handlePayloadAbsent() }
            Task { await self.loadLibrary(force: false) }
        } catch {
            connected = false
            setStatus(L("Не удалось подключиться: \(shortError(error))", "Could not connect: \(shortError(error))"), error: true)
            addLog("connect", L("ошибка: \(shortError(error))", "error: \(shortError(error))"))
        }
        connecting = false
    }

    func disconnect() {
        pollTask?.cancel()
        pollTask = nil
        connected = false
        payload = nil
        endCurrentSession()
        setStatus(L("Отключено", "Disconnected"))
        addLog("connect", L("отключено", "disconnected"))
    }

    // MARK: Опрос payload
    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                // Без payload опрашиваем реже.
                let seconds: UInt64 = self?.payload == nil ? 15 : 5
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                guard let self = self, self.connected else { return }
                await self.refreshPayload()
            }
        }
    }

    func refreshPayload() async {
        let target = ip
        if target.isEmpty { return }
        let st = try? await runBlocking { PayloadClient.probe(ip: target) }
        let new: PayloadClient.Status? = st ?? nil
        // Публикуем только заметные изменения (или раз в 30 с), иначе весь интерфейс перерисовывается при каждом опросе.
        if statusKey(new) != statusKey(payload) || Date().timeIntervalSince(lastUpdate ?? .distantPast) >= 30 {
            payload = new
            lastUpdate = Date()
        }
        if let p = new { handlePayloadStatus(p) }
        else { endCurrentSession() }
    }

    private func statusKey(_ p: PayloadClient.Status?) -> String {
        guard let p = p else { return "" }
        return "\(p.version)|\(p.titleId)|\(p.userName)|\(p.tempC)|\(p.socTempC)|\(p.fanPercent)"
    }

    private func handlePayloadStatus(_ p: PayloadClient.Status) {
        if p.titleId != currentTitle {
            endCurrentSession()
            if !p.titleId.isEmpty {
                currentTitle = p.titleId
                currentStart = Date()
                let name = gameName(p.titleId)
                addLog("playing", L("играет: \(name) (\(p.titleId))", "playing: \(name) (\(p.titleId))"))
                notify(L("Сейчас играет", "Now playing"), name)
            }
        }
        if p.tempC >= tempAlertC || p.socTempC >= tempAlertC {
            if Date().timeIntervalSince(lastTempAlert) > 600 {
                lastTempAlert = Date()
                notify(L("Перегрев PS4", "PS4 overheating"), L("Температура \(max(p.tempC, p.socTempC)) °C", "Temperature \(max(p.tempC, p.socTempC)) °C"))
            }
        }
    }

    private func endCurrentSession() {
        if !currentTitle.isEmpty {
            let end = Date()
            if end.timeIntervalSince(currentStart) > 10 {
                sessions.append(PlaySession(titleId: currentTitle, start: currentStart, end: end))
                saveSessions()
            }
        }
        currentTitle = ""
    }

    // MARK: Payload: согласие и отправка
    private func handlePayloadAbsent() async {
        if payloadDeclined { return }
        if payloadConsent {
            await sendPayload()
        } else {
            payloadAsk = true
        }
    }

    func acceptPayload() async {
        payloadConsent = true
        payloadDeclined = false
        payloadAsk = false
        await sendPayload()
    }

    func declinePayload() {
        payloadDeclined = true
        payloadAsk = false
        addLog("payload", L("пользователь отказался от payload", "user declined the payload"))
    }

    func revokePayloadConsent() {
        payloadConsent = false
        payloadDeclined = false
        addLog("payload", L("согласие на payload отозвано", "payload consent revoked"))
        showToast(L("Согласие отозвано", "Consent revoked"))
    }

    func enablePayloadAgain() {
        payloadDeclined = false
        payloadAsk = true
    }

    func sendPayload() async {
        let target = ip
        guard !target.isEmpty, !payloadBusy else { return }
        guard let data = PayloadClient.bundledPayload() else {
            showToast(L("Payload не найден в приложении", "Payload not found in the app"))
            return
        }
        payloadBusy = true
        defer { payloadBusy = false }
        let already: PayloadClient.Status? = (try? await runBlocking { PayloadClient.probe(ip: target) }) ?? nil
        if let a = already {
            payload = a
            showToast(L("Payload уже работает", "Payload is already running"))
            return
        }
        do {
            try await runBlocking { try PayloadClient.sendToBinLoader(ip: target, payload: data) }
            addLog("payload", L("payload отправлен в BinLoader (\(data.count) Б)", "payload sent to BinLoader (\(data.count) B)"))
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await refreshPayload()
                if payload != nil { break }
            }
            if payload != nil { showToast(L("Payload запущен", "Payload started")) }
            else { showToast(L("Payload не ответил. Продолжаю только с FTP.", "Payload did not respond. Continuing with FTP only.")) }
        } catch {
            addLog("payload", L("ошибка отправки: \(shortError(error))", "send error: \(shortError(error))"))
            showToast(L("BinLoader недоступен: \(shortError(error))", "BinLoader unavailable: \(shortError(error))"))
        }
    }

    func quitPayload() async {
        let target = ip
        let ok = (try? await runBlocking { PayloadClient.quit(ip: target) }) ?? false
        addLog("payload", ok ? L("payload остановлен", "payload stopped") : L("payload не подтвердил остановку", "payload did not confirm stopping"))
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await refreshPayload()
        showToast(ok ? L("Payload остановлен", "Payload stopped") : L("Остановка не подтверждена", "Stop not confirmed"))
    }

    /// Отправка произвольного .bin/.elf в BinLoader по выбору пользователя.
    func sendCustomPayload(_ url: URL) async {
        let target = ip
        guard !target.isEmpty else { showToast(L("Сначала подключитесь", "Connect first")); return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            showToast(L("Файл пуст или не читается", "File is empty or unreadable"))
            return
        }
        do {
            try await runBlocking { try PayloadClient.sendToBinLoader(ip: target, payload: data) }
            addLog("payload", L("отправлен \(url.lastPathComponent) (\(data.count) Б)", "sent \(url.lastPathComponent) (\(data.count) B)"))
            showToast(L("Отправлено: \(Self.payloadTitle(url.lastPathComponent))", "Sent: \(Self.payloadTitle(url.lastPathComponent))"))
        } catch {
            showToast(L("Ошибка: \(shortError(error))", "Error: \(shortError(error))"))
        }
    }

    // MARK: Запуск игр
    func launch(_ g: GameTitle) async {
        let target = ip
        guard let p = payload else {
            showToast(L("Нужен активный payload (Система → Payload)", "An active payload is required (System → Payload)"))
            return
        }
        let current = p.titleId
        let res: PayloadClient.LaunchResult
        if !current.isEmpty && current != g.id {
            addLog("launch", L("переключение \(current) → \(g.id)", "switching \(current) → \(g.id)"))
            res = await runBlockingNoThrow { PayloadClient.switchGame(ip: target, titleId: g.id, currentTitleId: current) }
        } else if current == g.id {
            showToast(L("Эта игра уже запущена", "This game is already running"))
            return
        } else {
            addLog("launch", L("запуск \(g.id)", "launching \(g.id)"))
            res = await runBlockingNoThrow { PayloadClient.launch(ip: target, titleId: g.id) }
        }
        addLog("launch", L("ответ: ok=\(res.ok) code=\(res.code) err=\(res.error) \(res.diag)", "reply: ok=\(res.ok) code=\(res.code) err=\(res.error) \(res.diag)"))
        if !res.ok {
            showToast(launchErrorText(res))
            return
        }
        // Успех подтверждаем только по «играет сейчас».
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await refreshPayload()
            if payload?.titleId == g.id {
                showToast(L("Запущено: \(g.name)", "Launched: \(g.name)"))
                notify(L("Игра запущена", "Game launched"), g.name)
                return
            }
        }
        showToast(L("Консоль приняла команду, но запуск не подтверждён", "The console accepted the command, but the launch is not confirmed"))
    }

    private func launchErrorText(_ r: PayloadClient.LaunchResult) -> String {
        switch r.error {
        case "current_changed": return L("Текущая игра изменилась — ничего не запущено", "The current game changed — nothing was launched")
        case "close_failed": return L("Не удалось закрыть текущую игру — ничего не запущено", "Could not close the current game — nothing was launched")
        case "no_reply": return L("Payload не ответил", "Payload did not respond")
        case "bad_reply": return L("Непонятный ответ payload", "Unrecognized payload reply")
        case "": return L("Консоль отклонила запуск (код \(r.code))", "The console rejected the launch (code \(r.code))")
        default: return L("Ошибка запуска: \(r.error)", "Launch error: \(r.error)")
        }
    }

    // MARK: Библиотека
    func loadLibrary(force: Bool) async {
        let target = ip
        guard !libraryLoading, !target.isEmpty else { return }
        libraryLoading = true
        libraryProgress = 0
        libraryStatus = games.isEmpty ? L("Читаю список игр…", "Reading the game list…") : L("Обновляю (\(games.count) в кэше)…", "Updating (\(games.count) cached)…")
        addLog("library", force ? L("обновление библиотеки (принудительно)", "library refresh (forced)") : L("обновление библиотеки", "library refresh"))
        let cached = games
        let lastProgress = Box<Date>(.distantPast)
        do {
            let res = try await runBlocking {
                try ConsoleService.loadLibrary(ip: target, cached: cached, force: force, progress: { [weak self] d, t in
                    let show = lastProgress.withLock { last -> Bool in
                        if d < t && Date().timeIntervalSince(last) < 0.3 { return false }
                        last = Date()
                        return true
                    }
                    guard show else { return }
                    Task { @MainActor in
                        self?.libraryProgress = Double(d) / Double(max(t, 1))
                        self?.libraryStatus = L("Читаю библиотеку: \(d) из \(t)", "Reading the library: \(d) of \(t)")
                    }
                })
            }
            if !res.games.isEmpty || games.isEmpty { games = res.games }
            saveLibraryCache()
            CoverCache.forgetMisses()
            coverVersion += 1
            libraryStatus = games.isEmpty
                ? L("PS4 ответила, но игр не найдено. Нажмите «Проверить FTP» на Главной.", "The PS4 responded, but no games were found. Tap “Check FTP” on the Home tab.")
                : L("Готово: \(games.count)", "Done: \(games.count)")
            addLog("library", L("готово: \(games.count) тайтлов\n\(res.diag)", "done: \(games.count) titles\n\(res.diag)"))
        } catch {
            libraryStatus = L("Ошибка: \(shortError(error))", "Error: \(shortError(error))")
            addLog("library", L("ошибка: \(shortError(error))", "error: \(shortError(error))"))
        }
        libraryLoading = false
        await loadTrophies()
    }

    func toggleFavorite(_ id: String) {
        if favorites.contains(id) { favorites.remove(id) } else { favorites.insert(id) }
    }

    func backupSaves(titleId: String?) async {
        let target = ip
        guard !backupBusy, !target.isEmpty else { return }
        backupBusy = true
        showToast(L("Копирую сохранения…", "Copying saves…"))
        do {
            let (dir, n) = try await runBlocking { try ConsoleService.backupSaves(ip: target, titleId: titleId, progress: { _ in }) }
            addLog("backup", L("сохранений скачано: \(n) → \(dir.lastPathComponent)", "saves downloaded: \(n) → \(dir.lastPathComponent)"))
            showToast(n > 0 ? L("Скопировано файлов: \(n). Папка «Backups» в Файлах.", "Files copied: \(n). See the “Backups” folder in Files.") : L("Сохранения не найдены", "No saves found"))
        } catch {
            showToast(L("Ошибка копирования: \(shortError(error))", "Copy error: \(shortError(error))"))
        }
        backupBusy = false
    }

    // MARK: Трофеи
    func loadTrophies() async {
        let target = ip
        guard !trophiesLoading, !target.isEmpty else { return }
        trophiesLoading = true
        trophyStatus = L("Читаю трофеи…", "Reading trophies…")
        do {
            let (res, diag) = try await runBlocking { try ConsoleService.loadTrophies(ip: target) }
            if res.schemaRecognized {
                trophies = res
                trophyStatus = ""
                saveTrophyCache()
            } else {
                // Не затираем сохранённые данные пустым результатом.
                trophyStatus = trophies.schemaRecognized
                    ? L("Не удалось обновить трофеи — показаны сохранённые данные", "Could not update trophies — showing saved data")
                    : L("База трофеев не найдена или схема не распознана", "Trophy database not found or its schema is not recognized")
            }
            addLog("trophies", L("наборов: \(res.sets.count)\n\(diag)", "sets: \(res.sets.count)\n\(diag)"))
        } catch {
            trophyStatus = L("Ошибка: \(shortError(error))", "Error: \(shortError(error))")
            addLog("trophies", L("ошибка: \(shortError(error))", "error: \(shortError(error))"))
        }
        trophiesLoading = false
    }

    // MARK: Захваты
    func scanCaptures() async {
        let target = ip
        guard !capturesLoading, !target.isEmpty else { return }
        capturesLoading = true
        captureStatus = L("Ищу фото и видео…", "Looking for photos and videos…")
        do {
            let list = try await runBlocking { try ConsoleService.scanCaptures(ip: target) }
            captures = list
            captureStatus = list.isEmpty ? L("Захватов не найдено", "No captures found") : L("Найдено: \(list.count)", "Found: \(list.count)")
            addLog("captures", L("найдено \(list.count)", "found \(list.count)"))
        } catch {
            captureStatus = L("Ошибка: \(shortError(error))", "Error: \(shortError(error))")
            addLog("captures", L("ошибка: \(shortError(error))", "error: \(shortError(error))"))
        }
        capturesLoading = false
    }

    func thumbnail(for c: Capture) async -> UIImage? {
        let key = c.remotePath as NSString
        if let img = thumbCache.object(forKey: key) { return img }
        let target = ip
        // Не больше двух загрузок одновременно; ушедшие с экрана ячейки пропускаем.
        while activeThumbs >= 2 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return nil }
        }
        activeThumbs += 1
        defer { activeThumbs -= 1 }
        let data: Data? = try? await runBlocking { ConsoleService.fetchThumb(ip: target, capture: c) }
        if let d = data, let img = UIImage(data: d) {
            thumbCache.setObject(img, forKey: key)
            return img
        }
        return nil
    }

    func captureTitle(_ c: Capture) -> String {
        if !c.gameId.isEmpty, let g = game(c.gameId) { return g.name }
        let n = c.gameFromName
        return n.isEmpty ? c.name : n
    }

    // MARK: Моды
    func loadMods() async {
        let target = ip
        guard !modsLoading, !target.isEmpty else { return }
        modsLoading = true
        modsStatus = L("Читаю моды…", "Reading mods…")
        do {
            mods = try await runBlocking { try ConsoleService.scanMods(ip: target) }
            modsStatus = ""
            addLog("mods", L("найдено файлов: \(mods.count)", "files found: \(mods.count)"))
        } catch {
            modsStatus = L("Ошибка: \(shortError(error))", "Error: \(shortError(error))")
        }
        modsLoading = false
    }

    func setMod(_ item: ModItem, enabled: Bool, game: String? = nil) async {
        let target = ip
        guard !modsBusy, !target.isEmpty else { return }
        modsBusy = true
        defer { modsBusy = false }
        do {
            let all = games.map { $0.id }
            try await runBlocking {
                try ConsoleService.setModEnabled(ip: target, item: item, enabled: enabled, game: game, allGames: all)
            }
            addLog("mods", L("\(enabled ? "включён" : "выключен"): \(item.path)", "\(enabled ? "enabled" : "disabled"): \(item.path)"))
        } catch {
            addLog("mods", L("ошибка \(item.path): \(shortError(error))", "error \(item.path): \(shortError(error))"))
            showToast(L("Ошибка: \(shortError(error))", "Error: \(shortError(error))"))
        }
        await loadMods()
    }

    // MARK: Тест скорости
    func runSpeedTests() async {
        if speedRunning { return }
        speedRunning = true
        speedLines = []
        let target = ip
        // 1) Интернет телефона
        speedLines.append(SpeedLine(title: L("Интернет телефона", "Phone internet"), value: L("измеряю…", "measuring…")))
        let phone = await measurePhoneInternet()
        speedLines[0].value = phone
        // 2) Локальная сеть до PS4 (FTP)
        speedLines.append(SpeedLine(title: L("Сеть до PS4", "Network to PS4"), value: L("измеряю…", "measuring…")))
        let remote = games.first.map { "/user/app/\($0.id)/app.pkg" } ?? "/system_data/priv/mms/app.db"
        let lan: String = (try? await runBlocking {
            let f = FtpClient(host: target)
            try f.connect()
            defer { f.close() }
            let start = Date()
            let bytes = try f.downloadLimited(remote, maxBytes: 32 * 1024 * 1024)
            let sec = max(Date().timeIntervalSince(start), 0.001)
            if bytes < 256 * 1024 { return L("файл слишком мал для измерения", "file is too small to measure") }
            return String(format: L("%.1f Мбит/с (%@)", "%.1f Mbps (%@)"), Double(bytes) * 8 / sec / 1_000_000, formatBytes(bytes))
        }) ?? L("ошибка измерения", "measurement error")
        speedLines[1].value = lan
        // 3) Интернет PS4 через payload
        speedLines.append(SpeedLine(title: L("Интернет PS4 (через payload)", "PS4 internet (via payload)"), value: payload == nil ? L("нужен payload", "payload required") : L("измеряю…", "measuring…")))
        if payload != nil {
            let r = await runBlockingNoThrow {
                PayloadClient.speedTest(ip: target, host: "cachefly.cachefly.net", port: 80,
                                        path: "/100mb.test", maxBytes: 32 * 1024 * 1024, timeoutMs: 15000, progress: nil)
            }
            if !r.error.isEmpty { speedLines[2].value = L("ошибка: \(r.error)", "error: \(r.error)") }
            else {
                let sec = max(Double(r.elapsedMs) / 1000, 0.001)
                speedLines[2].value = String(format: L("%.1f Мбит/с · задержка %lld мс", "%.1f Mbps · latency %lld ms"), Double(r.bytes) * 8 / sec / 1_000_000, r.latencyMs)
            }
        }
        speedRunning = false
    }

    private func measurePhoneInternet() async -> String {
        guard let url = URL(string: "https://speed.cloudflare.com/__down?bytes=15000000") else { return "—" }
        let start = Date()
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let sec = max(Date().timeIntervalSince(start), 0.001)
            return String(format: L("%.1f Мбит/с (%@)", "%.1f Mbps (%@)"), Double(data.count) * 8 / sec / 1_000_000, formatBytes(Int64(data.count)))
        } catch {
            return L("нет данных: \(shortError(error))", "no data: \(shortError(error))")
        }
    }

    // MARK: Оформление payload'ов (имя и иконка)

    struct PayloadMeta: Codable {
        var name: String?
        var symbol: String?
        var imageFile: String?
    }

    private var metaURL: URL { Paths.support.appendingPathComponent("payload_meta.json") }
    private var iconsDir: URL { Paths.dir(Paths.support, "payload_icons") }

    private func loadPayloadMeta() {
        if let d = try? Data(contentsOf: metaURL),
           let m = try? JSONDecoder().decode([String: PayloadMeta].self, from: d) { payloadMeta = m }
    }

    private func savePayloadMeta() {
        if let d = try? JSONEncoder().encode(payloadMeta) { try? d.write(to: metaURL) }
    }

    func payloadName(_ f: PayloadFile) -> String {
        let n = payloadMeta[f.id]?.name?.trimmingCharacters(in: .whitespaces) ?? ""
        return n.isEmpty ? Self.payloadTitle(f.name) : n
    }

    /// Имя пейлоада без расширения .bin/.elf (сам файл не переименовывается).
    static func payloadTitle(_ file: String) -> String {
        let ns = file as NSString
        let ext = ns.pathExtension.lowercased()
        return (ext == "bin" || ext == "elf") && !ns.deletingPathExtension.isEmpty ? ns.deletingPathExtension : file
    }

    func payloadSymbol(_ f: PayloadFile) -> String { payloadMeta[f.id]?.symbol ?? "bolt.fill" }

    func payloadImage(_ f: PayloadFile) -> UIImage? {
        guard let file = payloadMeta[f.id]?.imageFile else { return nil }
        if let i = iconCache.object(forKey: file as NSString) { return i }
        if let img = UIImage(contentsOfFile: iconsDir.appendingPathComponent(file).path) {
            iconCache.setObject(img, forKey: file as NSString)
            return img
        }
        return nil
    }

    func setPayloadStyle(_ f: PayloadFile, name: String, symbol: String?, image: UIImage?, clearImage: Bool) {
        var m = payloadMeta[f.id] ?? PayloadMeta()
        m.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name
        m.symbol = symbol
        if clearImage {
            if let old = m.imageFile { try? FileManager.default.removeItem(at: iconsDir.appendingPathComponent(old)) }
            m.imageFile = nil
        }
        if let img = image {
            let side: CGFloat = 256
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
            let scaled = renderer.image { _ in
                let r = max(side / img.size.width, side / img.size.height)
                let w = img.size.width * r, h = img.size.height * r
                img.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
            }
            let file = "\(abs(f.id.hashValue))_\(Int(Date().timeIntervalSince1970)).jpg"
            if let data = scaled.jpegData(compressionQuality: 0.85) {
                try? data.write(to: iconsDir.appendingPathComponent(file))
                if let old = m.imageFile { try? FileManager.default.removeItem(at: iconsDir.appendingPathComponent(old)) }
                m.imageFile = file
            }
        }
        payloadMeta[f.id] = m
        savePayloadMeta()
    }

    func resetPayloadStyle(_ f: PayloadFile) {
        if let old = payloadMeta[f.id]?.imageFile { try? FileManager.default.removeItem(at: iconsDir.appendingPathComponent(old)) }
        payloadMeta[f.id] = nil
        savePayloadMeta()
    }

    // MARK: Список payload

    private var payloadsDir: URL { Paths.dir(Paths.support, "payloads") }

    func loadLocalPayloads() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: payloadsDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        localPayloads = files.compactMap { u in
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return PayloadFile(name: u.lastPathComponent, path: u.path, size: Int64(size), remote: false)
        }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    func loadPayloads() async {
        loadLocalPayloads()
        let target = ip
        guard connected, !target.isEmpty, !payloadsLoading else { return }
        payloadsLoading = true
        do {
            remotePayloads = try await runBlocking { try ConsoleService.scanPayloads(ip: target) }
            addLog("payloads", L("на PS4 найдено: \(remotePayloads.count)", "found on PS4: \(remotePayloads.count)"))
        } catch {
            addLog("payloads", L("ошибка поиска: \(shortError(error))", "search error: \(shortError(error))"))
        }
        payloadsLoading = false
    }

    func importPayload(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dest = payloadsDir.appendingPathComponent(url.lastPathComponent)
        do {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 32 * 1024 * 1024 {
                showToast(L("Файл больше 32 МБ", "File is larger than 32 MB"))
                return
            }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url, to: dest)
            loadLocalPayloads()
            showToast(L("Добавлено: \(Self.payloadTitle(url.lastPathComponent))", "Added: \(Self.payloadTitle(url.lastPathComponent))"))
        } catch {
            showToast(L("Не удалось добавить: \(shortError(error))", "Could not add: \(shortError(error))"))
        }
    }

    func deleteLocalPayload(_ f: PayloadFile) {
        try? FileManager.default.removeItem(atPath: f.path)
        loadLocalPayloads()
    }

    func sendPayloadFile(_ f: PayloadFile) async {
        let target = ip
        guard connected, !target.isEmpty else { showToast(L("Сначала подключитесь к PS4", "Connect to your PS4 first")); return }
        if payloadSending != nil { return }
        payloadSending = f.id
        defer { payloadSending = nil }
        do {
            let data: Data
            if f.remote {
                data = try await runBlocking { try ConsoleService.fetchRemotePayload(ip: target, path: f.path) }
            } else {
                data = try Data(contentsOf: URL(fileURLWithPath: f.path))
            }
            if data.isEmpty { throw NetError(L("Файл пуст", "File is empty")) }
            var port = 9090
            do {
                try await runBlocking { try PayloadClient.sendToBinLoader(ip: target, payload: data, port: 9090) }
            } catch {
                // Резервный порт загрузчика ELF
                try await runBlocking { try PayloadClient.sendToBinLoader(ip: target, payload: data, port: 9021) }
                port = 9021
            }
            addLog("payloads", L("отправлен \(f.name) (\(data.count) Б) на порт \(port)", "sent \(f.name) (\(data.count) B) to port \(port)"))
            showToast(L("Отправлено: \(payloadName(f))", "Sent: \(payloadName(f))"))
        } catch {
            addLog("payloads", L("ошибка отправки \(f.name): \(shortError(error))", "error sending \(f.name): \(shortError(error))"))
            showToast(L("Ошибка: \(shortError(error))", "Error: \(shortError(error))"))
        }
    }

    func runDiagnostics() async {
        let t = ip.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { showToast(L("Сначала укажите IP", "Enter the IP first")); return }
        diagBusy = true
        let d = await runBlockingNoThrow { ConsoleService.diagnoseFtp(ip: t) }
        addLog("diag", d)
        diagText = technicalReport() + L("\n\nFTP-диагностика:\n", "\n\nFTP diagnostics:\n") + d
        diagBusy = false
    }

    // MARK: Отчёт
    func technicalReport() -> String {
        func mask(_ s: String) -> String {
            let parts = s.split(separator: ".")
            return parts.count == 4 ? "\(parts[0]).\(parts[1]).x.x" : s
        }
        var lines: [String] = []
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        lines.append("HEN Companion iOS v\(v)")
        lines.append("iOS \(UIDevice.current.systemVersion), \(UIDevice.current.model)")
        lines.append(L("IP консоли: \(mask(ip))", "Console IP: \(mask(ip))"))
        lines.append(L("Подключено: \(connected ? "да" : "нет")", "Connected: \(connected ? "yes" : "no")"))
        lines.append(L("HEN: \(hen.known ? hen.badge : "не определён") · баннер: \(hen.banner)", "HEN: \(hen.known ? hen.badge : "unknown") · banner: \(hen.banner)"))
        if let p = payload {
            lines.append(L("Payload: \(p.version) · прошивка \(p.firmware) · модель \(p.model) · игра \(p.titleId)", "Payload: \(p.version) · firmware \(p.firmware) · model \(p.model) · game \(p.titleId)"))
        } else { lines.append(L("Payload: не отвечает", "Payload: not responding")) }
        lines.append(L("Библиотека: \(games.count) · трофеев-наборов: \(trophies.sets.count) · захватов: \(captures.count) · модов: \(mods.count)", "Library: \(games.count) · trophy sets: \(trophies.sets.count) · captures: \(captures.count) · mods: \(mods.count)"))
        lines.append("")
        lines.append(L("Журнал:", "Log:"))
        let df = DateFormatter()
        df.dateFormat = "dd.MM HH:mm:ss"
        for e in log.prefix(60).reversed() {
            lines.append("[\(df.string(from: e.time))] \(e.tag): \(e.text.replacingOccurrences(of: ip, with: mask(ip)))")
        }
        return lines.joined(separator: "\n")
    }

    func clearCaches() {
        let fm = FileManager.default
        for name in ["thumbs", "captures", "trophies", "db"] {
            try? fm.removeItem(at: Paths.caches.appendingPathComponent(name))
        }
        try? fm.removeItem(at: Paths.support.appendingPathComponent("covers"))
        CoverCache.clear()
        for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix("stamp:") {
            UserDefaults.standard.removeObject(forKey: k)
        }
        thumbCache.removeAllObjects()
        coverVersion += 1
        showToast(L("Кэш очищен", "Cache cleared"))
    }
}

/// Блокирующая работа без ошибок.
func runBlockingNoThrow<T>(_ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { (cont: CheckedContinuation<T, Never>) in
        DispatchQueue.global(qos: .userInitiated).async {
            cont.resume(returning: work())
        }
    }
}
