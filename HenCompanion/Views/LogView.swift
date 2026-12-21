import SwiftUI

struct LogView: View {
    @EnvironmentObject var app: AppModel
    @State private var share: ShareItem?

    var body: some View {
        List {
            Section {
                Button { share = ShareItem(items: [app.technicalReport()]) } label: {
                    Label(L("Технический отчёт (поделиться)", "Technical report (share)"), systemImage: "square.and.arrow.up")
                }
                Button {
                    UIPasteboard.general.string = app.technicalReport()
                    app.showToast(L("Отчёт скопирован", "Report copied"))
                } label: { Label(L("Скопировать отчёт", "Copy report"), systemImage: "doc.on.doc") }
                Text(L("IP в отчёте маскируется, имя пользователя не включается.", "The IP is masked in the report and the user name is not included."))
                    .font(.caption).foregroundColor(app.theme.muted)
            }
            Section(L("Журнал действий", "Activity log")) {
                ForEach(app.log) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(LogView.fmt(e.time)) · \(e.tag)").font(.caption).foregroundColor(app.theme.accent)
                        Text(e.text).font(.footnote).foregroundColor(app.theme.text)
                    }
                }
            }
        }
        .listRowBackground(app.theme.card)
        .scrollContentBackground(.hidden)
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Журнал", "Log"))
        .sheet(item: $share) { ShareSheet(items: $0.items) }
    }

    static func fmt(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "dd.MM HH:mm:ss"
        return f.string(from: d)
    }
}

struct SettingsView: View {
    @EnvironmentObject var app: AppModel
    @AppStorage("reveal_hidden") private var revealHidden = false

    var body: some View {
        Form {
            Section(L("Консоль", "Console")) {
                TextField("IP PS4", text: $app.ip)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                TextField(L("Имя профиля (вручную)", "Profile name (manual)"), text: $app.manualName)
            }
            Section(L("Внешний вид", "Appearance")) {
                Picker(L("Язык", "Language"), selection: $app.language) {
                    ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                }
                Picker(L("Тема", "Theme"), selection: $app.themeKind) {
                    ForEach(ThemeKind.allCases) { Text($0.title).tag($0) }
                }
            }
            Section(L("Трофеи", "Trophies")) {
                Toggle(L("Всегда показывать скрытые трофеи", "Always show hidden trophies"), isOn: $revealHidden)
                Text(L("Выключено: скрытые трофеи закрыты, нажатие на карточку показывает название и описание. Глаз в углу экрана игры включает показ для всех сразу.", "Off: hidden trophies stay concealed; tapping a card reveals the name and description. The eye icon on a game’s screen reveals all of them at once."))
                    .font(.caption).foregroundColor(app.theme.muted)
            }
            Section(L("Уведомления и тревоги", "Notifications and alerts")) {
                Toggle(L("Уведомления (игра, перегрев)", "Notifications (game, overheating)"), isOn: $app.notifyEnabled)
                Stepper(L("Порог перегрева: \(app.tempAlertC) °C", "Overheat threshold: \(app.tempAlertC) °C"), value: $app.tempAlertC, in: 50...110, step: 5)
                Text(L("Уведомления приходят, пока приложение открыто: iOS не позволяет работать в фоне постоянно.", "Notifications arrive while the app is open: iOS does not allow running in the background continuously."))
                    .font(.caption).foregroundColor(app.theme.muted)
            }
            Section(L("Данные", "Data")) {
                Button(L("Очистить кэш (обложки, миниатюры, базы)", "Clear cache (covers, thumbnails, databases)")) { app.clearCaches() }
                Button(L("Обновить библиотеку полностью", "Fully refresh the library")) { Task { await app.loadLibrary(force: true) } }
            }
            Section(L("Обновления", "Updates")) {
                KeyValueRow(key: L("Установлена версия", "Installed version"), value: AppUpdate.currentVersion)
                Button(app.checkingUpdate ? L("Проверяю…", "Checking…") : L("Проверить обновления", "Check for updates")) {
                    Task { await app.checkForUpdate(manual: true) }
                }
                .disabled(app.checkingUpdate)
            }
            Section(L("О приложении", "About")) {
                Text(L("Порт HEN Companion на iOS (SwiftUI). Лицензия MIT. Приложение управляет только вашей собственной консолью в домашней сети, не распространяет игры и не содержит сторонних бинарников.", "iOS port of HEN Companion (SwiftUI). MIT license. The app controls only your own console on your home network, does not distribute games and contains no third-party binaries."))
                    .font(.footnote).foregroundColor(app.theme.muted)
            }
        }
        .scrollContentBackground(.hidden)
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Настройки", "Settings"))
    }
}
