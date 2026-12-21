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
            Button("Да, отправить") { Task { await app.acceptPayload() } }
            Button("Нет, только приложение", role: .cancel) { app.declinePayload() }
        } message: {
            Text("Необязательный open-source payload живёт только в памяти PS4 (выключили — исчез). Он даёт «Играет сейчас», температуру, запуск и переключение игр. Он только читает состояние; риск: ошибка в payload может перезагрузить консоль. Без него остальное приложение работает полностью. Отправить?")
        }
        .confirmationDialog("Найдено несколько консолей", isPresented: $app.showPickConsole, titleVisibility: .visible) {
            ForEach(app.foundConsoles, id: \.self) { addr in
                Button(addr) { app.ip = addr; Task { await app.connect() } }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Выберите вашу PS4")
        }
        .alert("IP консоли", isPresented: $app.showManualIP) {
            TextField("192.168.0.10", text: $ipDraft)
                .keyboardType(.numbersAndPunctuation)
            Button("Подключить") {
                app.ip = ipDraft.trimmingCharacters(in: .whitespaces)
                Task { await app.connect() }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Введите IP-адрес PS4 в вашей сети (Настройки PS4 → Сеть → Состояние подключения).")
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
                Text("ДИАГНОСТИКА").font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                if !app.libraryStatus.isEmpty {
                    Text(app.libraryStatus).font(.footnote).foregroundColor(app.theme.muted)
                }
                PrimaryButton(title: app.diagBusy ? "Проверяю…" : "Проверить FTP и собрать отчёт", icon: "stethoscope") {
                    Task { await app.runDiagnostics() }
                }
                if !app.diagText.isEmpty {
                    HStack(spacing: 10) {
                        SecondaryButton(title: "Копировать", icon: "doc.on.doc") {
                            UIPasteboard.general.string = app.diagText
                            app.showToast("Отчёт скопирован")
                        }
                        ShareLink(item: app.diagText) {
                            HStack { Image(systemName: "square.and.arrow.up"); Text("Отправить") }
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
                    Text(app.hen.known ? app.hen.badge : "HEN не определён")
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
                    Text(app.connected ? "Подключено" : "Не подключено")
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
                    Text("Обновлено: \(HomeView.timeString(t))").font(.caption).foregroundColor(app.theme.muted)
                }
                if app.discovering {
                    ProgressView(value: app.discoveryProgress)
                    SecondaryButton(title: "Отменить поиск", icon: "xmark") { app.cancelDiscovery() }
                } else {
                    HStack(spacing: 10) {
                        if app.connected {
                            PrimaryButton(title: "Отключить", icon: "bolt.slash.fill", destructive: true) { app.disconnect() }
                        } else {
                            PrimaryButton(title: "Подключить", icon: "bolt.fill") { Task { await app.connect() } }
                        }
                        SecondaryButton(title: "Найти PS4", icon: "magnifyingglass") { Task { await app.discover() } }
                    }
                    SecondaryButton(title: "Ввести IP вручную", icon: "keyboard") {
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
                Text("СЕЙЧАС ИГРАЕТ").font(.caption.weight(.semibold)).foregroundColor(app.theme.muted)
                if p.titleId.isEmpty {
                    Text("Ни одна игра не запущена").foregroundColor(app.theme.text)
                } else {
                    HStack(spacing: 12) {
                        CoverView(id: p.titleId).frame(width: 64, height: 64).cornerRadius(10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.gameName(p.titleId)).font(.headline).foregroundColor(app.theme.text)
                            Text(p.titleId).font(.caption).foregroundColor(app.theme.muted)
                            Text("Время (отслеживается приложением): \(formatDuration(app.monitoredSeconds(p.titleId)))")
                                .font(.caption).foregroundColor(app.theme.muted)
                        }
                    }
                }
                if p.tempC >= 0 || p.socTempC >= 0 {
                    Text("Температура: CPU \(p.tempC >= 0 ? "\(p.tempC) °C" : "—") · SoC \(p.socTempC >= 0 ? "\(p.socTempC) °C" : "—")")
                        .font(.footnote).foregroundColor(app.theme.muted)
                }
            }
        }
    }

    private var statsCard: some View {
        Card {
            VStack(spacing: 10) {
                KeyValueRow(key: "Игры и приложения", value: "\(app.games.count)")
                KeyValueRow(key: "Трофеи", value: app.trophies.totalTrophies > 0 ? "\(app.trophies.totalUnlocked) из \(app.trophies.totalTrophies)" : "—")
                KeyValueRow(key: "Payload", value: app.payload == nil ? "не активен" : "v\(app.payload!.version)")
                if app.libraryLoading {
                    ProgressView(value: app.libraryProgress)
                    Text(app.libraryStatus).font(.caption).foregroundColor(app.theme.muted)
                }
            }
        }
    }
}
