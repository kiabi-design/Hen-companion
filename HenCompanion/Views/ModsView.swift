import SwiftUI

struct ModsView: View {
    @EnvironmentObject var app: AppModel
    enum Tab: String, CaseIterable, Identifiable {
        case plugins, cheats, patches
        var id: String { rawValue }
        var title: String {
            switch self {
            case .plugins: return L("Плагины", "Plugins")
            case .cheats: return L("Читы", "Cheats")
            case .patches: return L("Моды", "Mods")
            }
        }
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
            if app.modsLoading { ProgressView(L("Читаю…", "Reading…")) }
            if !app.modsStatus.isEmpty && !app.modsLoading { note(app.modsStatus) }
            if !app.connected { note(L("Подключитесь к PS4 на вкладке «Главная».", "Connect to your PS4 on the Home tab.")) }
            switch tab {
            case .plugins: plugins
            case .cheats: cheats
            case .patches: patches
            }
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker(L("Раздел", "Section"), selection: $tab) {
                ForEach(Tab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(app.theme.bg)
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Моды и читы", "Mods & Cheats"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await app.loadMods() }
        .task(id: app.connected) { if app.connected { await app.loadMods() } }
    }

    @ViewBuilder private var plugins: some View {
        let list = items("plugins")
        let game = runningId
        Section {
            if list.isEmpty && !app.modsLoading { note(L("Плагинов нет в /data/GoldHEN/plugins", "No plugins in /data/GoldHEN/plugins")) }
            ForEach(list) { pluginRow($0, game: game) }
        } header: {
            Text(game.isEmpty ? L("Для всех игр", "For all games") : L("Только для: \(app.gameName(game))", "Only for: \(app.gameName(game))"))
        } footer: {
            Text(L("Список берётся из папки GoldHEN/plugins. Что загружать, GoldHEN читает из plugins.ini — приложение меняет его за вас (копия в plugins.ini.bak). Перезапустите игру, чтобы изменения подействовали.", "The list comes from the GoldHEN/plugins folder. GoldHEN reads what to load from plugins.ini — the app edits it for you (backup in plugins.ini.bak). Restart the game for changes to take effect."))
        }
    }

    private func pluginRow(_ m: ModItem, game: String) -> some View {
        let id = game.lowercased()
        let everywhere = m.scopes.contains("default")
        let on = game.isEmpty ? m.enabled : !m.isRenamedOff && (everywhere || m.scopes.contains(id))
        let subtitle: String
        if !on { subtitle = L("Выключен", "Disabled") }
        else if everywhere { subtitle = L("Включён для всех игр", "Enabled for all games") }
        else if !game.isEmpty { subtitle = L("Включён для этой игры", "Enabled for this game") }
        else { subtitle = L("Только: ", "Only: ") + m.scopes.map { app.gameName($0.uppercased()) }.joined(separator: ", ") }
        return toggleRow(m, subtitle: subtitle, isOn: on, game: game.isEmpty ? nil : game)
    }

    @ViewBuilder private var cheats: some View {
        let all = items("cheats")
        let running = runningId
        let list = running.isEmpty ? all : all.filter { $0.titleId.caseInsensitiveCompare(running) == .orderedSame }
        Section {
            if list.isEmpty && !app.modsLoading {
                note(running.isEmpty ? L("Читов на консоли нет", "No cheats on the console") : L("Для этой игры читов нет", "No cheats for this game"))
            }
            ForEach(list) { cheatRow($0) }
        } header: {
            Text(running.isEmpty ? L("Все читы (\(list.count))", "All cheats (\(list.count))") : L("Запущена: \(app.gameName(running))", "Running: \(app.gameName(running))"))
        } footer: {
            Text(app.payload == nil
                 ? L("Без payload приложение не знает, какая игра запущена, поэтому показаны все читы.", "Without the payload the app does not know which game is running, so all cheats are shown.")
                 : L("Переключатель включает и выключает файл читов. Отдельные читы внутри него выбираются в игре через меню GoldHEN.", "The switch turns the cheat file on and off. Individual cheats in it are selected in-game via the GoldHEN menu."))
        }
    }

    @ViewBuilder private var patches: some View {
        let list = items("patches")
        Section {
            if list.isEmpty && !app.modsLoading { note(L("Модов и патчей нет", "No mods or patches")) }
            ForEach(list) { toggleRow($0, subtitle: $0.fileName, isOn: $0.enabled) }
        } footer: {
            Text(L("Выключение переименовывает файл в .disabled.", "Disabling renames the file to .disabled."))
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
                      m.enabled ? "" : L("выключен", "disabled")].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundColor(app.theme.muted)
                if let v = app.game(m.titleId)?.version, !v.isEmpty, !m.cheatVersion.isEmpty {
                    Text(v == m.cheatVersion ? L("Подходит к вашей версии игры", "Matches your game version") : L("Версия игры \(v) — может не подойти", "Game version \(v) — may not work"))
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
    @State private var message = L("Читаю файл…", "Reading the file…")

    var body: some View {
        List {
            if !item.enabled {
                Button(L("Включить этот файл", "Enable this file")) {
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
                message = file.format == "mc4" ? L("Файл MC4 зашифрован: список виден только в меню GoldHEN.", "The MC4 file is encrypted: the list is visible only in the GoldHEN menu.") : L("Не удалось разобрать файл", "Could not parse the file")
            } else {
                message = names.isEmpty ? L("В файле нет читов", "The file has no cheats") : ""
            }
        } catch {
            message = L("Ошибка: \(shortError(error))", "Error: \(shortError(error))")
        }
    }
}
