import SwiftUI

struct LogView: View {
    @EnvironmentObject var app: AppModel
    @State private var share: ShareItem?

    var body: some View {
        List {
            Section {
                Button { share = ShareItem(items: [app.technicalReport()]) } label: {
                    Label("Технический отчёт (поделиться)", systemImage: "square.and.arrow.up")
                }
                Button {
                    UIPasteboard.general.string = app.technicalReport()
                    app.showToast("Отчёт скопирован")
                } label: { Label("Скопировать отчёт", systemImage: "doc.on.doc") }
                Text("IP в отчёте маскируется, имя пользователя не включается.")
                    .font(.caption).foregroundColor(app.theme.muted)
            }
            Section("Журнал действий") {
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
        .navigationTitle("Журнал")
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
            Section("Консоль") {
                TextField("IP PS4", text: $app.ip)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                TextField("Имя профиля (вручную)", text: $app.manualName)
            }
            Section("Внешний вид") {
                Picker("Тема", selection: $app.themeKind) {
                    ForEach(ThemeKind.allCases) { Text($0.title).tag($0) }
                }
            }
            Section("Трофеи") {
                Toggle("Всегда показывать скрытые трофеи", isOn: $revealHidden)
                Text("Выключено: скрытые трофеи закрыты, нажатие на карточку показывает название и описание. Глаз в углу экрана игры включает показ для всех сразу.")
                    .font(.caption).foregroundColor(app.theme.muted)
            }
            Section("Уведомления и тревоги") {
                Toggle("Уведомления (игра, перегрев)", isOn: $app.notifyEnabled)
                Stepper("Порог перегрева: \(app.tempAlertC) °C", value: $app.tempAlertC, in: 50...110, step: 5)
                Text("Уведомления приходят, пока приложение открыто: iOS не позволяет работать в фоне постоянно.")
                    .font(.caption).foregroundColor(app.theme.muted)
            }
            Section("Данные") {
                Button("Очистить кэш (обложки, миниатюры, базы)") { app.clearCaches() }
                Button("Обновить библиотеку полностью") { Task { await app.loadLibrary(force: true) } }
            }
            Section("Обновления") {
                KeyValueRow(key: "Установлена версия", value: AppUpdate.currentVersion)
                Button(app.checkingUpdate ? "Проверяю…" : "Проверить обновления") {
                    Task { await app.checkForUpdate(manual: true) }
                }
                .disabled(app.checkingUpdate)
            }
            Section("О приложении") {
                Text("Порт HEN Companion на iOS (SwiftUI). Лицензия MIT. Приложение управляет только вашей собственной консолью в домашней сети, не распространяет игры и не содержит сторонних бинарников.")
                    .font(.footnote).foregroundColor(app.theme.muted)
            }
        }
        .scrollContentBackground(.hidden)
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Настройки")
    }
}
