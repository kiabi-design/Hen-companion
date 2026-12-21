import SwiftUI

struct HomeView: View {
    @EnvironmentObject var app: AppModel
    @State private var ipDraft = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                profileCard
                connectionCard
                if let p = app.payload { nowPlayingCard(p) }
                if app.connected { statsCard }
                diagCard
            }
            .padding()
            .hidesTabBarOnScroll()
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("HEN Companion")
        .refreshable { await app.connect(); await app.refreshPayload() }
        .alert("Payload HEN Companion", isPresented: $app.payloadAsk) {
            Button(L("Да, отправить", "Yes, send")) { Task { await app.acceptPayload() } }
            Button(L("Нет, только приложение", "No, app only"), role: .cancel) { app.declinePayload() }
        } message: {
            Text(L("Необязательный open-source payload живёт только в памяти PS4 (выключили — исчез). Он даёт «Играет сейчас», температуру, запуск и переключение игр. Он только читает состояние; риск: ошибка в payload может перезагрузить консоль. Без него остальное приложение работает полностью. Отправить?", "The optional open-source payload lives only in PS4 memory (it is gone once you power off). It provides “Now playing”, temperature, and game launching and switching. It only reads the console state; the risk is that a bug in the payload could reboot the console. The rest of the app works fully without it. Send it?"))
        }
        .confirmationDialog(L("Найдено несколько консолей", "Several consoles found"), isPresented: $app.showPickConsole, titleVisibility: .visible) {
            ForEach(app.foundConsoles, id: \.self) { addr in
                Button(addr) { app.ip = addr; Task { await app.connect() } }
            }
            Button(L("Отмена", "Cancel"), role: .cancel) {}
        } message: {
            Text(L("Выберите вашу PS4", "Choose your PS4"))
        }
        .alert(L("IP консоли", "Console IP"), isPresented: $app.showManualIP) {
            TextField("192.168.0.10", text: $ipDraft)
                .keyboardType(.numbersAndPunctuation)
            Button(L("Подключить", "Connect")) {
                app.ip = ipDraft.trimmingCharacters(in: .whitespaces)
                Task { await app.connect() }
            }
            Button(L("Отмена", "Cancel"), role: .cancel) {}
        } message: {
            Text(L("Введите IP-адрес PS4 в вашей сети (Настройки PS4 → Сеть → Состояние подключения).", "Enter your PS4’s IP address on your network (PS4 Settings → Network → View Connection Status)."))
        }
    }

    static func timeString(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: d)
    }

    private var diagCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("ДИАГНОСТИКА", "DIAGNOSTICS")).font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                if !app.libraryStatus.isEmpty {
                    Text(app.libraryStatus).font(.footnote).foregroundColor(app.theme.muted)
                }
                PrimaryButton(title: app.diagBusy ? L("Проверяю…", "Checking…") : L("Проверить FTP и собрать отчёт", "Check FTP and build a report"), icon: "stethoscope") {
                    Task { await app.runDiagnostics() }
                }
                if !app.diagText.isEmpty {
                    HStack(spacing: 10) {
                        SecondaryButton(title: L("Копировать", "Copy"), icon: "doc.on.doc") {
                            UIPasteboard.general.string = app.diagText
                            app.showToast(L("Отчёт скопирован", "Report copied"))
                        }
                        ShareLink(item: app.diagText) {
                            HStack { Image(systemName: "square.and.arrow.up"); Text(L("Отправить", "Send")) }
                                .frame(maxWidth: .infinity).padding(.vertical, 11)
                                .foregroundColor(app.theme.accent)
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(app.theme.accent.opacity(0.6), lineWidth: 1))
                        }
                    }
                    Text(app.diagText).font(.system(size: 11, design: .monospaced))
                        .foregroundColor(app.theme.text).textSelection(.enabled)
                }
            }
        }
    }

    private var profileCard: some View {
        Card {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(app.theme.accent)
                    Text(String(app.displayName.prefix(1)).uppercased())
                        .font(.title.weight(.bold)).foregroundColor(.white)
                }
                .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.displayName).font(.title3.weight(.semibold)).foregroundColor(app.theme.text)
                    Text(app.hen.known ? app.hen.badge : L("HEN не определён", "HEN not detected"))
                        .font(.subheadline).foregroundColor(app.theme.muted)
                }
                Spacer()
            }
        }
    }

    private var connectionCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    StatusDot(color: app.connected ? app.theme.good : (app.statusIsError ? app.theme.bad : app.theme.muted))
                    Text(app.connected ? L("Подключено", "Connected") : L("Не подключено", "Not connected"))
                        .font(.headline).foregroundColor(app.theme.text)
                    Spacer()
                    if app.connecting { ProgressView() }
                }
                Text(app.statusText).font(.subheadline)
                    .foregroundColor(app.statusIsError ? app.theme.bad : app.theme.muted)
                HStack {
                    Text("IP").foregroundColor(app.theme.muted)
                    TextField("192.168.0.10", text: $app.ip)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .padding(8)
                        .background(app.theme.bg.opacity(0.7))
                        .cornerRadius(8)
                        .foregroundColor(app.theme.text)
                }
                if let t = app.lastUpdate, app.connected {
                    Text(L("Обновлено: \(HomeView.timeString(t))", "Updated: \(HomeView.timeString(t))")).font(.caption).foregroundColor(app.theme.muted)
                }
                if app.discovering {
                    ProgressView(value: app.discoveryProgress)
                    SecondaryButton(title: L("Отменить поиск", "Cancel search"), icon: "xmark") { app.cancelDiscovery() }
                } else {
                    HStack(spacing: 10) {
                        if app.connected {
                            PrimaryButton(title: L("Отключить", "Disconnect"), icon: "bolt.slash.fill", destructive: true) { app.disconnect() }
                        } else {
                            PrimaryButton(title: L("Подключить", "Connect"), icon: "bolt.fill") { Task { await app.connect() } }
                        }
                        SecondaryButton(title: L("Найти PS4", "Find PS4"), icon: "magnifyingglass") { Task { await app.discover() } }
                    }
                    SecondaryButton(title: L("Ввести IP вручную", "Enter IP manually"), icon: "keyboard") {
                        ipDraft = app.ip
                        app.showManualIP = true
                    }
                }
            }
        }
    }

    private func nowPlayingCard(_ p: PayloadClient.Status) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("СЕЙЧАС ИГРАЕТ", "NOW PLAYING")).font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                if p.titleId.isEmpty {
                    Text(L("Ни одна игра не запущена", "No game is running")).foregroundColor(app.theme.text)
                } else {
                    HStack(spacing: 12) {
                        CoverView(id: p.titleId).frame(width: 64, height: 64).cornerRadius(10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.gameName(p.titleId)).font(.headline).foregroundColor(app.theme.text)
                            Text(p.titleId).font(.caption).foregroundColor(app.theme.muted)
                            Text(L("Время (отслеживается приложением): \(formatDuration(app.monitoredSeconds(p.titleId)))", "Time (tracked by the app): \(formatDuration(app.monitoredSeconds(p.titleId)))"))
                                .font(.caption).foregroundColor(app.theme.muted)
                        }
                    }
                }
                if p.tempC >= 0 || p.socTempC >= 0 {
                    Text(L("Температура: CPU \(p.tempC >= 0 ? "\(p.tempC) °C" : "—") · SoC \(p.socTempC >= 0 ? "\(p.socTempC) °C" : "—")", "Temperature: CPU \(p.tempC >= 0 ? "\(p.tempC) °C" : "—") · SoC \(p.socTempC >= 0 ? "\(p.socTempC) °C" : "—")"))
                        .font(.footnote).foregroundColor(app.theme.muted)
                }
            }
        }
    }

    private var statsCard: some View {
        Card {
            VStack(spacing: 10) {
                KeyValueRow(key: L("Игры и приложения", "Games and apps"), value: "\(app.games.count)")
                KeyValueRow(key: L("Трофеи", "Trophies"), value: app.trophies.totalTrophies > 0 ? L("\(app.trophies.totalUnlocked) из \(app.trophies.totalTrophies)", "\(app.trophies.totalUnlocked) of \(app.trophies.totalTrophies)") : "—")
                KeyValueRow(key: "Payload", value: app.payload == nil ? L("не активен", "inactive") : "v\(app.payload!.version)")
                if app.libraryLoading {
                    ProgressView(value: app.libraryProgress)
                    Text(app.libraryStatus).font(.caption).foregroundColor(app.theme.muted)
                }
            }
        }
    }
}
