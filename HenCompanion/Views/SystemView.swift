import SwiftUI

struct SystemView: View {
    @EnvironmentObject var app: AppModel
    @State private var rpi = "проверяю…"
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
                        Text("СЕРВИСЫ").font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        KeyValueRow(key: "FTP (2121)", value: app.connected ? "работает · \(app.hen.badge)" + (ftpMs >= 0 ? " · \(ftpMs) мс" : "") : "нет связи")
                        KeyValueRow(key: "RPI (12800)", value: rpi)
                        KeyValueRow(key: "Payload (9023)", value: app.payload == nil ? "не активен" : "v\(app.payload!.version)")
                        Text("BinLoader (9090) намеренно не проверяется: пустое соединение может сбить его.")
                            .font(.caption2).foregroundColor(app.theme.muted)
                    }
                }
                if let p = app.payload {
                    Card {
                        VStack(spacing: 8) {
                            Text("КОНСОЛЬ").font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !p.consoleName.isEmpty { KeyValueRow(key: "Имя", value: p.consoleName) }
                            if !p.model.isEmpty { KeyValueRow(key: "Модель", value: p.model) }
                            if !p.firmware.isEmpty { KeyValueRow(key: "Прошивка", value: p.firmware) }
                            if !p.userName.isEmpty { KeyValueRow(key: "Пользователь", value: p.userName) }
                            if p.uptimeSeconds >= 0 { KeyValueRow(key: "Включена", value: formatDuration(p.uptimeSeconds)) }
                            if p.directMemBytes > 0 { KeyValueRow(key: "Память", value: formatBytes(p.directMemBytes)) }
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("ТЕМПЕРАТУРА").font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                            HStack {
                                tempTile("CPU", p.tempC)
                                tempTile("SoC", p.socTempC)
                            }
                            KeyValueRow(key: "Кулер", value: p.fanPercent >= 0 ? "\(p.fanPercent)%" : "недоступно на этой прошивке")
                            Text("Порог тревоги: \(app.tempAlertC) °C (меняется в настройках)").font(.caption).foregroundColor(app.theme.muted)
                        }
                    }
                    if p.totalBytes > 0 {
                        Card {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("ПАМЯТЬ ДИСКА").font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                                ProgressView(value: Double(p.totalBytes - max(p.freeBytes, 0)) / Double(p.totalBytes))
                                Text("Свободно \(formatBytes(p.freeBytes)) из \(formatBytes(p.totalBytes))")
                                    .font(.subheadline).foregroundColor(app.theme.text)
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("PAYLOAD").font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                        if app.payload == nil {
                            PrimaryButton(title: app.payloadBusy ? "Отправляю…" : "Включить payload", icon: "bolt.fill") {
                                if !app.connected { app.showToast("Сначала подключитесь"); return }
                                app.enablePayloadAgain()
                            }
                        } else {
                            SecondaryButton(title: "Остановить payload", icon: "stop.fill") { Task { await app.quitPayload() } }
                        }
                        if app.hasPayloadConsent {
                            SecondaryButton(title: "Отозвать согласие", icon: "hand.raised.fill") { app.revokePayloadConsent() }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("ТЕСТ СКОРОСТИ").font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                        Text("Запускается только по нажатию. Интернет PS4 измеряется через payload (cachefly.cachefly.net, до 32 МБ, ничего не пишется на диск).")
                            .font(.footnote).foregroundColor(app.theme.muted)
                        PrimaryButton(title: app.speedRunning ? "Измеряю…" : "Измерить", icon: "speedometer") {
                            if !app.connected { app.showToast("Сначала подключитесь"); return }
                            Task { await app.runSpeedTests() }
                        }
                        ForEach(app.speedLines) { l in KeyValueRow(key: l.title, value: l.value) }
                        if app.speedRunning {
                            SecondaryButton(title: "Отменить", icon: "xmark") { PayloadClient.cancelSpeedTest() }
                        }
                    }
                }
            }
            .padding()
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Система")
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
        rpi = r.open ? "открыт · \(r.ms) мс" : "закрыт (откройте RPI на PS4)"
        ftpMs = (try? await runBlocking {
            let f = FtpClient(host: target)
            try f.connect()
            defer { f.close() }
            return f.connectMs
        }) ?? -1
    }
}
