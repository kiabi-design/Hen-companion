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

    func install(url: URL, ip: String, log: @escaping (String) -> Void) async {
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
        set("Проверяю RPI на консоли…")
        guard let localIp = NetworkUtil.localIPv4() else {
            set("Не удалось определить IP телефона в Wi-Fi", ok: false)
            return
        }
        do {
            let srv = try PkgServer(fileURL: url)
            try srv.start()
            server = srv
            let token = String(Int(Date().timeIntervalSince1970), radix: 16)
            let link = "http://\(localIp):\(srv.port)/pkg/\(token).pkg"
            let res: String? = await runBlockingNoThrow { ConsoleService.rpiRegister(ip: ip, url: link) }
            if res == nil {
                log("RPI принял \(name)")
                set("RPI принял установку. Следите за прогрессом на ТВ и не сворачивайте приложение.")
                let total = srv.fileSize
                let deadline = Date().addingTimeInterval(6 * 3600)
                while Date() < deadline && !cancel.withLock({ $0 }) {
                    let served = srv.servedBytes
                    progress = Double(min(served, total)) / Double(max(total, 1))
                    set("Раздаю \(name): \(formatBytes(served)) из \(formatBytes(total))")
                    if served >= total { break }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                log("файл отдан RPI: \(name)")
                set("Файл передан консоли. Завершите установку на ТВ.")
                return
            }
            srv.stop()
            server = nil
            if res == "closed" {
                set("RPI закрыт — отправляю в /data/pkg по FTP…")
                log("RPI закрыт; fallback FTP")
            } else {
                set("RPI не принял (\(res ?? "")). Отправляю по FTP…", ok: false)
                log("RPI не принял: \(res ?? "")")
            }
            let flag = cancel
            try await runBlocking {
                try ConsoleService.uploadPkg(ip: ip, file: url, name: name, progress: { [weak self] s, t in
                    if t > 0 { Task { @MainActor in self?.progress = Double(s) / Double(t) } }
                }, isCancelled: { flag.withLock { $0 } })
            }
            log("pkg отправлен в /data/pkg: \(name)")
            set("Готово: файл в /data/pkg. Установите его через Package Installer GoldHEN.")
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

    init(initialPkg: URL? = nil) { self.initialPkg = initialPkg }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Установить .pkg").font(.headline).foregroundColor(app.theme.text)
                        Text("Откройте на PS4 приложение Remote Package Installer (RPI): телефон раздаст файл по Wi-Fi и запустит установку. Если RPI закрыт, файл уйдёт по FTP в /data/pkg — установите его через Package Installer GoldHEN. Приложение должно оставаться на экране.")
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
                        if im.busy { SecondaryButton(title: "Остановить", icon: "xmark") { im.stop() } }
                        if im.busy || !im.status.isEmpty {
                            if im.busy { ProgressView(value: im.progress) }
                            Text(im.status).font(.footnote).foregroundColor(im.good ? app.theme.muted : app.theme.bad)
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

    private func install(_ url: URL, temporary: Bool = false) {
        Task {
            await im.install(url: url, ip: app.ip, log: { app.addLog("install", $0) })
            if temporary { removeTemporaryCopy(url) }
        }
    }
}
