import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class InstallModel: ObservableObject {
    @Published var status = ""
    @Published var progress = 0.0
    @Published var busy = false
    @Published var good = true
    private let cancel = Box<Bool>(false)
    private var server: PkgServer?

    func stop() {
        cancel.withLock { $0 = true }
        server?.stop()
    }

    private func set(_ text: String, ok: Bool = true) { status = text; good = ok }

    static let rpiTitleId = "FLTZ00003"

    private func rpiOpen(_ ip: String) async -> Bool {
        await runBlockingNoThrow { NetworkUtil.portOpen(ip: ip, port: 12800, timeout: 2) }
    }

    /// Ждёт Remote Package Installer; если можно, сам запускает его через payload.
    private func waitForRPI(ip: String, autoLaunch: Bool) async -> Bool {
        if await rpiOpen(ip) { return true }
        if autoLaunch {
            set(L("Запускаю Remote Package Installer на PS4…", "Starting Remote Package Installer on the PS4…"))
            let rpiId = Self.rpiTitleId
            _ = await runBlockingNoThrow { PayloadClient.launch(ip: ip, titleId: rpiId) }
        }
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline && !cancel.withLock({ $0 }) {
            if !autoLaunch { set(L("Откройте на PS4 Remote Package Installer — жду…", "Open Remote Package Installer on the PS4 — waiting…")) }
            if await rpiOpen(ip) { return true }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        return false
    }

    func install(url: URL, ip: String, autoLaunch: Bool, copyOnly: Bool = false, log: @escaping (String) -> Void) async {
        if busy { return }
        busy = true
        cancel.withLock { $0 = false }
        progress = 0
        UIApplication.shared.isIdleTimerDisabled = true
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            UIApplication.shared.isIdleTimerDisabled = false
            busy = false
            server?.stop()
            server = nil
        }
        let name = url.lastPathComponent
        do {
            if copyOnly {
                set(L("Копирую в /data/pkg…", "Copying to /data/pkg…"))
                let flag = cancel
                try await runBlocking {
                    try ConsoleService.uploadPkg(ip: ip, file: url, name: name, progress: { [weak self] s, t in
                        if t > 0 { Task { @MainActor in self?.progress = Double(s) / Double(t) } }
                    }, isCancelled: { flag.withLock { $0 } })
                }
                log(L("pkg скопирован в /data/pkg: \(name)", "pkg copied to /data/pkg: \(name)"))
                set(L("Файл в /data/pkg. Это копирование, а не установка.", "The file is in /data/pkg. It was copied, not installed."))
                return
            }
            guard await waitForRPI(ip: ip, autoLaunch: autoLaunch) else {
                set(L("Remote Package Installer не отвечает. Без него PS4 не может начать установку по сети: установите и откройте его.", "Remote Package Installer is not responding. The PS4 cannot start a network install without it: install it and open it."), ok: false)
                return
            }
            guard let localIp = NetworkUtil.localIPv4() else {
                set(L("Не удалось определить IP телефона в Wi-Fi", "Could not determine the phone’s Wi-Fi IP address"), ok: false)
                return
            }
            let srv = try PkgServer(fileURL: url)
            try srv.start()
            server = srv
            let token = String(Int(Date().timeIntervalSince1970), radix: 16)
            let link = "http://\(localIp):\(srv.port)/pkg/\(token).pkg"
            set(L("Регистрирую установку…", "Registering the install…"))
            let reply: String? = await runBlockingNoThrow {
                ConsoleService.rpi(ip: ip, path: "/api/install", json: "{\"type\":\"direct\",\"packages\":[\"\(link)\"]}")
            }
            guard let body = reply, ConsoleService.rpiSucceeded(body) else {
                log(L("RPI не принял: \(reply ?? "нет ответа")", "RPI rejected: \(reply ?? "no reply")"))
                set(L("PS4 не приняла установку: \(reply ?? "нет ответа от RPI")", "The PS4 rejected the install: \(reply ?? "no reply from RPI")"), ok: false)
                return
            }
            let task = ConsoleService.rpiNumber(body, "task_id")
            if task == -1 { set(L("Этот пакет уже установлен.", "This package is already installed.")); return }
            log(L("RPI принял \(name)", "RPI accepted \(name)"))
            set(L("Идёт установка. Не сворачивайте приложение.", "Installing. Keep the app open."))
            let total = srv.fileSize
            var last: Int64 = 0
            var lastChange = Date()
            var hadProgress = false      // RPI хотя бы раз отдал прогресс задачи
            var lastFraction = 0.0       // последний известный прогресс (0...1)
            var misses = 0               // подряд ответов без прогресса
            var completeSince: Date?     // с какого момента передача показывает 100%
            let deadline = Date().addingTimeInterval(12 * 3600)
            while Date() < deadline && !cancel.withLock({ $0 }) {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                var info: String?
                if let id = task {
                    info = await runBlockingNoThrow {
                        ConsoleService.rpi(ip: ip, path: "/api/get_task_progress", json: "{\"task_id\":\(id)}")
                    }
                }
                if let p = info, ConsoleService.rpiSucceeded(p),
                   let length = ConsoleService.rpiNumber(p, "length_total"), length > 0,
                   let done = ConsoleService.rpiNumber(p, "transferred_total") {
                    if let code = ConsoleService.rpiNumber(p, "error"), code != 0 {
                        set(String(format: L("PS4 сообщила об ошибке 0x%llX", "The PS4 reported error 0x%llX"), code), ok: false)
                        return
                    }
                    hadProgress = true
                    misses = 0
                    lastFraction = Double(min(done, length)) / Double(length)
                    progress = lastFraction
                    set(L("Устанавливаю \(name): \(formatBytes(done)) из \(formatBytes(length))", "Installing \(name): \(formatBytes(done)) of \(formatBytes(length))"))
                    if done >= length {
                        // Раздачу не обрываем сразу: даём PS4 спокойно дочитать файл.
                        if completeSince == nil { completeSince = Date() }
                        set(L("Пакет передан. PS4 завершает установку…", "Package transferred. The PS4 is finishing the install…"))
                        if Date().timeIntervalSince(completeSince!) > 20 {
                            set(L("Пакет передан полностью. PS4 завершает установку.", "Package fully transferred. The PS4 is finishing the install."))
                            return
                        }
                    } else {
                        completeSince = nil
                    }
                } else {
                    misses += 1
                    // Задача пропала из RPI уже после полной передачи: PS4 закончила установку.
                    if hadProgress && lastFraction >= 0.98 && misses >= 8 {
                        progress = 1
                        set(L("Установка завершена. Проверьте игру на PS4.", "Install complete. Check the game on the PS4."))
                        log(L("RPI: задача \(name) закрыта", "RPI: task for \(name) closed"))
                        return
                    }
                    if hadProgress { continue }
                    // RPI не отдаёт прогресс: ориентируемся на переданные байты.
                    let served = srv.servedBytes
                    if served != last { last = served; lastChange = Date() }
                    progress = Double(min(served, total)) / Double(max(total, 1))
                    set(L("Передаю \(name): \(formatBytes(min(served, total))) из \(formatBytes(total))", "Transferring \(name): \(formatBytes(min(served, total))) of \(formatBytes(total))"))
                    if served >= total && Date().timeIntervalSince(lastChange) > 60 {
                        set(L("Файл передан. Проверьте установку в уведомлениях PS4.", "File transferred. Check the install in the PS4 notifications."))
                        return
                    }
                }
            }
            set(L("Передача остановлена", "Transfer stopped"), ok: false)
        } catch {
            set(L("Ошибка: \(shortError(error))", "Error: \(shortError(error))"), ok: false)
            log(L("ошибка установки: \(shortError(error))", "install error: \(shortError(error))"))
        }
    }
}

struct InstallView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    /// Файл, перетащенный в приложение.
    private let initialPkg: URL?
    @StateObject private var im = InstallModel()
    @State private var payloadURL: URL?
    @State private var folderPkgs: [URL] = []

    init(initialPkg: URL? = nil) { self.initialPkg = initialPkg }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("Установить .pkg", "Install .pkg")).font(.headline).foregroundColor(app.theme.text)
                        Text(L("Нужен Remote Package Installer (RPI) на PS4. Телефон раздаёт файл по Wi-Fi, PS4 устанавливает его. Приложение должно оставаться на экране.", "Requires Remote Package Installer (RPI) on the PS4. The phone serves the file over Wi-Fi and the PS4 installs it. The app must stay on screen."))
                            .font(.footnote).foregroundColor(app.theme.muted)
                        if let pkg = initialPkg {
                            Text(pkg.lastPathComponent).font(.subheadline.weight(.semibold)).foregroundColor(app.theme.text)
                        }
                        PrimaryButton(title: im.busy ? L("Идёт передача…", "Transferring…") : (initialPkg == nil ? L("Выбрать .pkg", "Choose .pkg") : L("Установить", "Install")), icon: "doc.badge.plus") {
                            if !app.connected { app.showToast(L("Сначала подключитесь", "Connect first")); return }
                            if im.busy { return }
                            if let pkg = initialPkg { install(pkg); return }
                            FilePicker.present { urls in
                                if let u = urls.first { install(u, temporary: true) }
                            }
                        }
                        if !im.busy {
                            SecondaryButton(title: L("Только скопировать на PS4", "Copy to PS4 only"), icon: "square.and.arrow.up") {
                                if !app.connected { app.showToast(L("Сначала подключитесь", "Connect first")); return }
                                if let pkg = initialPkg { install(pkg, copyOnly: true); return }
                                FilePicker.present { urls in
                                    if let u = urls.first { install(u, temporary: true, copyOnly: true) }
                                }
                            }
                        }
                        if im.busy { SecondaryButton(title: L("Остановить", "Stop"), icon: "xmark") { im.stop() } }
                        if im.busy || !im.status.isEmpty {
                            if im.busy { ProgressView(value: im.progress) }
                            Text(im.status).font(.footnote).foregroundColor(im.good ? app.theme.muted : app.theme.bad)
                        }
                    }
                }
                if initialPkg == nil {
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L("Большие .pkg без копирования", "Large .pkg files without copying")).font(.headline).foregroundColor(app.theme.text)
                            Text(L("Переместите файл в папку этого приложения через «Файлы» — он появится здесь и не будет занимать место дважды.", "Move the file into this app’s folder using Files — it will appear here without taking up space twice."))
                                .font(.footnote).foregroundColor(app.theme.muted)
                            ForEach(folderPkgs, id: \.self) { pkg in
                                SecondaryButton(title: pkg.lastPathComponent, icon: "shippingbox.fill") {
                                    if !app.connected { app.showToast(L("Сначала подключитесь", "Connect first")); return }
                                    install(pkg)
                                }
                                .disabled(im.busy)
                            }
                            Button(L("Обновить список", "Refresh list")) { scanFolder() }.font(.footnote)
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("Отправить свой payload", "Send your own payload")).font(.headline).foregroundColor(app.theme.text)
                        Text(L("Файл .bin/.elf уйдёт в BinLoader GoldHEN (порт 9090). Отправляйте только то, чему доверяете: payload выполняется на консоли.", "A .bin/.elf file goes to GoldHEN BinLoader (port 9090). Only send what you trust: the payload runs on the console."))
                            .font(.footnote).foregroundColor(app.theme.muted)
                        SecondaryButton(title: L("Выбрать .bin / .elf", "Choose .bin / .elf"), icon: "bolt.fill") {
                            if !app.connected { app.showToast(L("Сначала подключитесь", "Connect first")); return }
                            FilePicker.present { payloadURL = $0.first }
                        }
                    }
                }
                Text(L("Приложение не распространяет игры и защищённый контент.", "The app does not distribute games or protected content."))
                    .font(.caption).foregroundColor(app.theme.muted)
            }
            .padding()
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Установка", "Install"))
        .onAppear { scanFolder() }
        .toolbar {
            if initialPkg != nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Закрыть", "Close")) { dismiss() }.disabled(im.busy)
                }
            }
        }
        .interactiveDismissDisabled(im.busy)
        .confirmationDialog(L("Отправить payload на консоль?", "Send the payload to the console?"), isPresented: Binding(get: { payloadURL != nil }, set: { if !$0 { payloadURL = nil } }), titleVisibility: .visible) {
            Button(L("Отправить в BinLoader", "Send to BinLoader"), role: .destructive) {
                if let u = payloadURL { Task { await app.sendCustomPayload(u) } }
                payloadURL = nil
            }
            Button(L("Отмена", "Cancel"), role: .cancel) { payloadURL = nil }
        } message: {
            Text(payloadURL.map { AppModel.payloadTitle($0.lastPathComponent) } ?? "")
        }
    }

    private func scanFolder() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.documents, includingPropertiesForKeys: nil)) ?? []
        folderPkgs = files.filter { $0.pathExtension.lowercased() == "pkg" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func install(_ url: URL, temporary: Bool = false, copyOnly: Bool = false) {
        // Автозапуск RPI только когда на консоли не открыта игра, чтобы её не закрыть.
        let autoLaunch = app.payload != nil && (app.payload?.titleId ?? "").isEmpty
        Task {
            await im.install(url: url, ip: app.ip, autoLaunch: autoLaunch, copyOnly: copyOnly,
                             log: { app.addLog("install", $0) })
            if temporary { removeTemporaryCopy(url) }
        }
    }
}
