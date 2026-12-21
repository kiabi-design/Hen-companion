import SwiftUI

struct ModsView: View {
    @EnvironmentObject var app: AppModel
    enum Tab: String, CaseIterable, Identifiable {
        case plugins = "Плагины", cheats = "Читы", patches = "Моды"
        var id: String { rawValue }
    }
    @State private var tab = Tab.plugins

    private var runningId: String { app.payload?.titleId ?? "" }

    private func items(_ kind: String) -> [ModItem] {
        app.mods.filter { $0.kind == kind }.sorted {
            (title($0).lowercased(), $0.fileName) < (title($1).lowercased(), $1.fileName)
        }
    }

    private func title(_ m: ModItem) -> String {
        m.kind == "plugins" || m.titleId.isEmpty ? m.baseName : app.gameName(m.titleId)
    }

    var body: some View {
        List {
            if app.modsLoading { ProgressView("Читаю…") }
            if !app.modsStatus.isEmpty && !app.modsLoading { note(app.modsStatus) }
            if !app.connected { note("Подключитесь к PS4 на вкладке «Главная».") }
            switch tab {
            case .plugins: plugins
            case .cheats: cheats
            case .patches: patches
            }
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("Раздел", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(app.theme.bg)
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Моды и читы")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await app.loadMods() }
        .task(id: app.connected) { if app.connected { await app.loadMods() } }
    }

    @ViewBuilder private var plugins: some View {
        let list = items("plugins")
        let game = runningId
        Section {
            if list.isEmpty && !app.modsLoading { note("Плагинов нет в /data/GoldHEN/plugins") }
            ForEach(list) { pluginRow($0, game: game) }
        } header: {
            Text(game.isEmpty ? "Для всех игр" : "Только для: \(app.gameName(game))")
        } footer: {
            Text("Список берётся из папки GoldHEN/plugins. Что загружать, GoldHEN читает из plugins.ini — приложение меняет его за вас (копия в plugins.ini.bak). Перезапустите игру, чтобы изменения подействовали.")
        }
    }

    private func pluginRow(_ m: ModItem, game: String) -> some View {
        let id = game.lowercased()
        let everywhere = m.scopes.contains("default")
        let on = game.isEmpty ? m.enabled : !m.isRenamedOff && (everywhere || m.scopes.contains(id))
        let subtitle: String
        if !on { subtitle = "Выключен" }
        else if everywhere { subtitle = "Включён для всех игр" }
        else if !game.isEmpty { subtitle = "Включён для этой игры" }
        else { subtitle = "Только: " + m.scopes.map { app.gameName($0.uppercased()) }.joined(separator: ", ") }
        return toggleRow(m, subtitle: subtitle, isOn: on, game: game.isEmpty ? nil : game)
    }

    @ViewBuilder private var cheats: some View {
        let all = items("cheats")
        let running = runningId
        let list = running.isEmpty ? all : all.filter { $0.titleId.caseInsensitiveCompare(running) == .orderedSame }
        Section {
            if list.isEmpty && !app.modsLoading {
                note(running.isEmpty ? "Читов на консоли нет" : "Для этой игры читов нет")
            }
            ForEach(list) { cheatRow($0) }
        } header: {
            Text(running.isEmpty ? "Все читы (\(list.count))" : "Запущена: \(app.gameName(running))")
        } footer: {
            Text(app.payload == nil
                 ? "Без payload приложение не знает, какая игра запущена, поэтому показаны все читы."
                 : "Переключатель включает и выключает файл читов. Отдельные читы внутри него выбираются в игре через меню GoldHEN.")
        }
    }

    @ViewBuilder private var patches: some View {
        let list = items("patches")
        Section {
            if list.isEmpty && !app.modsLoading { note("Модов и патчей нет") }
            ForEach(list) { toggleRow($0, subtitle: $0.fileName, isOn: $0.enabled) }
        } footer: {
            Text("Выключение переименовывает файл в .disabled.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundColor(app.theme.muted).listRowBackground(app.theme.card)
    }

    private func toggleRow(_ m: ModItem, subtitle: String, isOn: Bool, game: String? = nil) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { on in Task { await app.setMod(m, enabled: on, game: game) } })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title(m)).foregroundColor(app.theme.text)
                Text(subtitle).font(.caption).foregroundColor(app.theme.muted)
            }
        }
        .disabled(app.modsBusy || app.modsLoading)
        .listRowBackground(app.theme.card)
    }

    private func cheatRow(_ m: ModItem) -> some View {
        HStack(spacing: 12) {
        Toggle("", isOn: Binding(get: { m.enabled }, set: { on in Task { await app.setMod(m, enabled: on) } }))
            .labelsHidden()
            .disabled(app.modsBusy || app.modsLoading)
        NavigationLink { CheatDetailView(item: m) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title(m)).foregroundColor(app.theme.text)
                Text([m.titleId, m.cheatVersion.isEmpty ? "" : "v\(m.cheatVersion)", m.format.uppercased(),
                      m.enabled ? "" : "выключен"].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundColor(app.theme.muted)
                if let v = app.game(m.titleId)?.version, !v.isEmpty, !m.cheatVersion.isEmpty {
                    Text(v == m.cheatVersion ? "Подходит к вашей версии игры" : "Версия игры \(v) — может не подойти")
                        .font(.caption2).foregroundColor(v == m.cheatVersion ? app.theme.good : app.theme.warn)
                }
            }
        }
        }
        .listRowBackground(app.theme.card)
    }
}

struct CheatDetailView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let item: ModItem
    @State private var names: [String] = []
    @State private var message = "Читаю файл…"

    var body: some View {
        List {
            if !item.enabled {
                Button("Включить этот файл") {
                    Task { await app.setMod(item, enabled: true); dismiss() }
                }
                .listRowBackground(app.theme.card)
            }
            if !message.isEmpty {
                Text(message).foregroundColor(app.theme.muted).listRowBackground(app.theme.card)
            }
            ForEach(Array(names.enumerated()), id: \.offset) { pair in
                Text(pair.element).foregroundColor(app.theme.text).listRowBackground(app.theme.card)
            }
        }
        .scrollContentBackground(.hidden)
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(app.gameName(item.titleId))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        let ip = app.ip
        let file = item
        do {
            let result = try await runBlocking { try ConsoleService.cheatNames(ip: ip, item: file) }
            names = result ?? []
            if result == nil {
                message = file.format == "mc4" ? "Файл MC4 зашифрован: список виден только в меню GoldHEN." : "Не удалось разобрать файл"
            } else {
                message = names.isEmpty ? "В файле нет читов" : ""
            }
        } catch {
            message = "Ошибка: \(shortError(error))"
        }
    }
}
