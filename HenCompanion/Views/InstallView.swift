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
            set("Запускаю Remote Package Installer на PS4…")
            let rpiId = Self.rpiTitleId
            _ = await runBlockingNoThrow { PayloadClient.launch(ip: ip, titleId: rpiId) }
        }
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline && !cancel.withLock({ $0 }) {
            if !autoLaunch { set("Откройте на PS4 Remote Package Installer — жду…") }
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
                set("Копирую в /data/pkg…")
                let flag = cancel
                try await runBlocking {
                    try ConsoleService.uploadPkg(ip: ip, file: url, name: name, progress: { [weak self] s, t in
                        if t > 0 { Task { @MainActor in self?.progress = Double(s) / Double(t) } }
                    }, isCancelled: { flag.withLock { $0 } })
                }
                log("pkg скопирован в /data/pkg: \(name)")
                set("Файл в /data/pkg. Это копирование, а не установка.")
                return
            }
            guard await waitForRPI(ip: ip, autoLaunch: autoLaunch) else {
                set("Remote Package Installer не отвечает. Без него PS4 не может начать установку по сети: установите и откройте его.", ok: false)
                return
            }
            guard let localIp = NetworkUtil.localIPv4() else {
                set("Не удалось определить IP телефона в Wi-Fi", ok: false)
                return
            }
            let srv = try PkgServer(fileURL: url)
            try srv.start()
            server = srv
            let token = String(Int(Date().timeIntervalSince1970), radix: 16)
            let link = "http://\(localIp):\(srv.port)/pkg/\(token).pkg"
            set("Регистрирую установку…")
            let reply: String? = await runBlockingNoThrow {
                ConsoleService.rpi(ip: ip, path: "/api/install", json: "{\"type\":\"direct\",\"packages\":[\"\(link)\"]}")
            }
            guard let body = reply, ConsoleService.rpiSucceeded(body) else {
                log("RPI не принял: \(reply ?? "нет ответа")")
                set("PS4 не приняла установку: \(reply ?? "нет ответа от RPI")", ok: false)
                return
            }
            let task = ConsoleService.rpiNumber(body, "task_id")
            if task == -1 { set("Этот пакет уже установлен."); return }
            log("RPI принял \(name)")
            set("Идёт установка. Не сворачивайте приложение.")
            let total = srv.fileSize
            var last: Int64 = 0
            var lastChange = Date()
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
                        set(String(format: "PS4 сообщила об ошибке 0x%llX", code), ok: false)
                        return
                    }
                    progress = Double(min(done, length)) / Double(length)
                    set("Устанавливаю \(name): \(formatBytes(done)) из \(formatBytes(length))")
                    if done >= length {
                        set("Пакет передан полностью. PS4 завершает установку.")
                        return
                    }
                } else {
                    // RPI не отдаёт прогресс: ориентируемся на переданные байты.
                    let served = srv.servedBytes
                    if served != last { last = served; lastChange = Date() }
                    progress = Double(min(served, total)) / Double(max(total, 1))
                    set("Передаю \(name): \(formatBytes(min(served, total))) из \(formatBytes(total))")
                    if served >= total && Date().timeIntervalSince(lastChange) > 60 {
                        set("Файл передан. Проверьте установку в уведомлениях PS4.")
                        return
                    }
                }
            }
            set("Передача остановлена", ok: false)
        } catch {
            set("Ошибка: \(shortError(error))", ok: false)
            log("ошибка установки: \(shortError(error))")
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
                        Text("Установить .pkg").font(.headline).foregroundColor(app.theme.text)
                        Text("Нужен Remote Package Installer (RPI) на PS4. Телефон раздаёт файл по Wi-Fi, PS4 устанавливает его. Приложение должно оставаться на экране.")
                            .font(.footnote).foregroundColor(app.theme.muted)
                        if let pkg = initialPkg {
                            Text(pkg.lastPathComponent).font(.subheadline.weight(.semibold)).foregroundColor(app.theme.text)
                        }
                        PrimaryButton(title: im.busy ? "Идёт передача…" : (initialPkg == nil ? "Выбрать .pkg" : "Установить"), icon: "doc.badge.plus") {
                            if !app.connected { app.showToast("Сначала подключитесь"); return }
                            if im.busy { return }
                            if let pkg = initialPkg { install(pkg); return }
                            FilePicker.present { urls in
                                if let u = urls.first { install(u, temporary: true) }
                            }
                        }
                        if !im.busy {
                            SecondaryButton(title: "Только скопировать на PS4", icon: "square.and.arrow.up") {
                                if !app.connected { app.showToast("Сначала подключитесь"); return }
                                if let pkg = initialPkg { install(pkg, copyOnly: true); return }
                                FilePicker.present { urls in
                                    if let u = urls.first { install(u, temporary: true, copyOnly: true) }
                                }
                            }
                        }
                        if im.busy { SecondaryButton(title: "Остановить", icon: "xmark") { im.stop() } }
                        if im.busy || !im.status.isEmpty {
                            if im.busy { ProgressView(value: im.progress) }
                            Text(im.status).font(.footnote).foregroundColor(im.good ? app.theme.muted : app.theme.bad)
                        }
                    }
                }
                if initialPkg == nil {
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Большие .pkg без копирования").font(.headline).foregroundColor(app.theme.text)
                            Text("Переместите файл в папку этого приложения через «Файлы» — он появится здесь и не будет занимать место дважды.")
                                .font(.footnote).foregroundColor(app.theme.muted)
                            ForEach(folderPkgs, id: \.self) { pkg in
                                SecondaryButton(title: pkg.lastPathComponent, icon: "shippingbox.fill") {
                                    if !app.connected { app.showToast("Сначала подключитесь"); return }
                                    install(pkg)
                                }
                                .disabled(im.busy)
                            }
                            Button("Обновить список") { scanFolder() }.font(.footnote)
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Отправить свой payload").font(.headline).foregroundColor(app.theme.text)
                        Text("Файл .bin/.elf уйдёт в BinLoader GoldHEN (порт 9090). Отправляйте только то, чему доверяете: payload выполняется на консоли.")
                            .font(.footnote).foregroundColor(app.theme.muted)
                        SecondaryButton(title: "Выбрать .bin / .elf", icon: "bolt.fill") {
                            if !app.connected { app.showToast("Сначала подключитесь"); return }
                            FilePicker.present { payloadURL = $0.first }
                        }
                    }
                }
                Text("Приложение не распространяет игры и защищённый контент.")
                    .font(.caption).foregroundColor(app.theme.muted)
            }
            .padding()
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Установка")
        .onAppear { scanFolder() }
        .toolbar {
            if initialPkg != nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }.disabled(im.busy)
                }
            }
        }
        .interactiveDismissDisabled(im.busy)
        .confirmationDialog("Отправить payload на консоль?", isPresented: Binding(get: { payloadURL != nil }, set: { if !$0 { payloadURL = nil } }), titleVisibility: .visible) {
            Button("Отправить в BinLoader", role: .destructive) {
                if let u = payloadURL { Task { await app.sendCustomPayload(u) } }
                payloadURL = nil
            }
            Button("Отмена", role: .cancel) { payloadURL = nil }
        } message: {
            Text(payloadURL?.lastPathComponent ?? "")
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
