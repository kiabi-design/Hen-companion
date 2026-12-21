import SwiftUI

struct SystemView: View {
    @EnvironmentObject var app: AppModel
    @State private var rpi = L("проверяю…", "checking…")
    @State private var ftpMs = -1

    private func tempColor(_ t: Int) -> Color {
        if t < 0 { return app.theme.muted }
        if t < 65 { return app.theme.good }
        if t < 75 { return app.theme.warn }
        return app.theme.bad
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Card {
                    VStack(spacing: 8) {
                        Text(L("СЕРВИСЫ", "SERVICES")).font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        KeyValueRow(key: "FTP (2121)", value: app.connected ? L("работает · \(app.hen.badge)", "running · \(app.hen.badge)") + (ftpMs >= 0 ? L(" · \(ftpMs) мс", " · \(ftpMs) ms") : "") : L("нет связи", "no connection"))
                        KeyValueRow(key: "RPI (12800)", value: rpi)
                        KeyValueRow(key: "Payload (9023)", value: app.payload == nil ? L("не активен", "inactive") : "v\(app.payload!.version)")
                        Text(L("BinLoader (9090) намеренно не проверяется: пустое соединение может сбить его.", "BinLoader (9090) is deliberately not checked: an empty connection can crash it."))
                            .font(.caption2).foregroundColor(app.theme.muted)
                    }
                }
                if let p = app.payload {
                    Card {
                        VStack(spacing: 8) {
                            Text(L("КОНСОЛЬ", "CONSOLE")).font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !p.consoleName.isEmpty { KeyValueRow(key: L("Имя", "Name"), value: p.consoleName) }
                            if !p.model.isEmpty { KeyValueRow(key: L("Модель", "Model"), value: p.model) }
                            if !p.firmware.isEmpty { KeyValueRow(key: L("Прошивка", "Firmware"), value: p.firmware) }
                            if !p.userName.isEmpty { KeyValueRow(key: L("Пользователь", "User"), value: p.userName) }
                            if p.uptimeSeconds >= 0 { KeyValueRow(key: L("Включена", "Uptime"), value: formatDuration(p.uptimeSeconds)) }
                            if p.directMemBytes > 0 { KeyValueRow(key: L("Память", "Memory"), value: formatBytes(p.directMemBytes)) }
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L("ТЕМПЕРАТУРА", "TEMPERATURE")).font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                            HStack {
                                tempTile("CPU", p.tempC)
                                tempTile("SoC", p.socTempC)
                            }
                            KeyValueRow(key: L("Кулер", "Fan"), value: p.fanPercent >= 0 ? "\(p.fanPercent)%" : L("недоступно на этой прошивке", "not available on this firmware"))
                            Text(L("Порог тревоги: \(app.tempAlertC) °C (меняется в настройках)", "Alert threshold: \(app.tempAlertC) °C (change it in Settings)")).font(.caption).foregroundColor(app.theme.muted)
                        }
                    }
                    if p.totalBytes > 0 {
                        Card {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L("ПАМЯТЬ ДИСКА", "DISK SPACE")).font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                                ProgressView(value: Double(p.totalBytes - max(p.freeBytes, 0)) / Double(p.totalBytes))
                                Text(L("Свободно \(formatBytes(p.freeBytes)) из \(formatBytes(p.totalBytes))", "\(formatBytes(p.freeBytes)) free of \(formatBytes(p.totalBytes))"))
                                    .font(.subheadline).foregroundColor(app.theme.text)
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("PAYLOAD").font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                        if app.payload == nil {
                            PrimaryButton(title: app.payloadBusy ? L("Отправляю…", "Sending…") : L("Включить payload", "Enable payload"), icon: "bolt.fill") {
                                if !app.connected { app.showToast(L("Сначала подключитесь", "Connect first")); return }
                                app.enablePayloadAgain()
                            }
                        } else {
                            SecondaryButton(title: L("Остановить payload", "Stop payload"), icon: "stop.fill") { Task { await app.quitPayload() } }
                        }
                        if app.hasPayloadConsent {
                            SecondaryButton(title: L("Отозвать согласие", "Revoke consent"), icon: "hand.raised.fill") { app.revokePayloadConsent() }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("ТЕСТ СКОРОСТИ", "SPEED TEST")).font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                        Text(L("Запускается только по нажатию. Интернет PS4 измеряется через payload (cachefly.cachefly.net, до 32 МБ, ничего не пишется на диск).", "Runs only when tapped. PS4 internet is measured via the payload (cachefly.cachefly.net, up to 32 MB, nothing is written to disk)."))
                            .font(.footnote).foregroundColor(app.theme.muted)
                        PrimaryButton(title: app.speedRunning ? L("Измеряю…", "Measuring…") : L("Измерить", "Measure"), icon: "speedometer") {
                            if !app.connected { app.showToast(L("Сначала подключитесь", "Connect first")); return }
                            Task { await app.runSpeedTests() }
                        }
                        ForEach(app.speedLines) { l in KeyValueRow(key: l.title, value: l.value) }
                        if app.speedRunning {
                            SecondaryButton(title: L("Отменить", "Cancel"), icon: "xmark") { PayloadClient.cancelSpeedTest() }
                        }
                    }
                }
            }
            .padding()
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Система", "System"))
        .refreshable { await load() }
        .task { await load() }
    }

    private func tempTile(_ title: String, _ t: Int) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundColor(app.theme.muted)
            Text(t >= 0 ? "\(t) °C" : "—").font(.title2.bold()).foregroundColor(tempColor(t))
        }
        .frame(maxWidth: .infinity).padding(10)
        .background(tempColor(t).opacity(0.15)).cornerRadius(12)
    }

    private func load() async {
        await app.refreshPayload()
        let target = app.ip
        if target.isEmpty { return }
        let r = await runBlockingNoThrow { NetworkUtil.rpiProbe(ip: target) }
        rpi = r.open ? L("открыт · \(r.ms) мс", "open · \(r.ms) ms") : L("закрыт (откройте RPI на PS4)", "closed (open RPI on the PS4)")
        ftpMs = (try? await runBlocking {
            let f = FtpClient(host: target)
            try f.connect()
            defer { f.close() }
            return f.connectMs
        }) ?? -1
    }
}
