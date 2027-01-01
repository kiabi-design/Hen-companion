import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var app: AppModel
    enum Tab: String, CaseIterable, Identifiable {
        case games, apps, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .games: return L("Игры", "Games")
            case .apps: return L("Приложения", "Apps")
            case .all: return L("Все", "All")
            }
        }
    }
    enum SortMode: String, CaseIterable, Identifiable {
        case ps4, name, size
        var id: String { rawValue }
        var title: String {
            switch self {
            case .ps4: return L("Как на PS4", "As on PS4")
            case .name: return L("По имени", "By name")
            case .size: return L("По размеру", "By size")
            }
        }
    }
    @State private var tab = Tab.games
    @State private var sort = SortMode.ps4
    @State private var search = ""
    @State private var onlyFav = false
    @State private var shareItem: ShareItem?

    private var filtered: [GameTitle] {
        var list = app.games.filter { g in
            switch tab {
            case .games: return !g.isApp
            case .apps: return g.isApp
            case .all: return true
            }
        }
        if onlyFav { list = list.filter { app.favorites.contains($0.id) } }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty { list = list.filter { $0.name.lowercased().contains(q) || $0.id.lowercased().contains(q) } }
        switch sort {
        case .ps4: list.sort { $0.order < $1.order }
        case .name: list.sort { $0.name.lowercased() < $1.name.lowercased() }
        case .size: list.sort { $0.displaySize > $1.displaySize }
        }
        return list
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Picker(L("Раздел", "Section"), selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                if app.libraryLoading {
                    VStack(spacing: 4) {
                        ProgressView(value: app.libraryProgress)
                        Text(app.libraryStatus).font(.caption).foregroundColor(app.theme.muted)
                    }
                }

                if app.games.isEmpty && !app.libraryLoading {
                    NotConnectedView(text: app.connected
                                     ? L("Библиотека пуста. Потяните вниз или нажмите «Обновить».", "The library is empty. Pull down or tap “Refresh”.")
                                     : L("Подключитесь к PS4 на вкладке «Главная», чтобы увидеть игры.", "Connect to your PS4 on the Home tab to see your games."))
                    if !app.libraryStatus.isEmpty {
                        Text(app.libraryStatus).font(.footnote).foregroundColor(app.theme.warn).multilineTextAlignment(.center)
                    }
                } else {
                    let list = filtered
                    Text(L("\(list.count) шт.", "\(list.count) items")).font(.caption).foregroundColor(app.theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 14) {
                        ForEach(list) { g in
                            NavigationLink(value: g) { tile(g) }.buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding()
            .hidesTabBarOnScroll()
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Библиотека", "Library"))
        .navigationDestination(for: GameTitle.self) { GameDetailView(gameId: $0.id) }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: L("Название или ID", "Title or ID"))
        .refreshable { await app.loadLibrary(force: false) }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { onlyFav.toggle() } label: { Image(systemName: onlyFav ? "star.fill" : "star") }
                Menu {
                    Picker(L("Сортировка", "Sort"), selection: $sort) {
                        ForEach(SortMode.allCases) { Text($0.title).tag($0) }
                    }
                    Button { Task { await app.loadLibrary(force: false) } } label: { Label(L("Обновить", "Refresh"), systemImage: "arrow.clockwise") }
                    Button { Task { await app.loadLibrary(force: true) } } label: { Label(L("Обновить полностью", "Full refresh"), systemImage: "arrow.triangle.2.circlepath") }
                    Button { shareLibrary() } label: { Label(L("Поделиться библиотекой", "Share library"), systemImage: "square.and.arrow.up") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(item: $shareItem) { ShareSheet(items: $0.items) }
    }

    private func tile(_ g: GameTitle) -> some View {
        VStack(spacing: 5) {
            ZStack(alignment: .topTrailing) {
                CoverView(id: g.id).cornerRadius(12)
                if app.favorites.contains(g.id) {
                    Image(systemName: "star.fill").foregroundColor(.yellow).padding(5)
                        .background(Color.black.opacity(0.5)).clipShape(Circle()).padding(4)
                }
                if app.payload?.titleId == g.id {
                    Image(systemName: "play.circle.fill").foregroundColor(app.theme.good).padding(4)
                }
                if g.dbOnly == true {
                    Image(systemName: "externaldrive.badge.xmark").font(.caption).foregroundColor(app.theme.warn)
                        .padding(5).background(Color.black.opacity(0.55)).clipShape(Circle()).padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            Text(g.name).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                .foregroundColor(app.theme.text)
            if g.displaySize > 0 {
                Text(formatBytes(g.displaySize)).font(.caption2).foregroundColor(app.theme.muted)
            }
        }
    }

    @MainActor
    private func shareLibrary() {
        let games = Array(filtered.prefix(30))
        if games.isEmpty { return }
        let content = LibraryShareImage(games: games, count: filtered.count, name: app.displayName, theme: app.theme)
        let r = ImageRenderer(content: content)
        r.scale = 2
        if let img = r.uiImage {
            shareItem = ShareItem(items: [img])
        }
    }
}

struct LibraryShareImage: View {
    let games: [GameTitle]
    let count: Int
    let name: String
    let theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Библиотека PS4 — \(name)", "PS4 library — \(name)")).font(.title2.bold()).foregroundColor(.white)
            Text(L("Игр и приложений: \(count)", "Games and apps: \(count)")).foregroundColor(theme.muted)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 8), count: 5), spacing: 8) {
                ForEach(games) { g in
                    Group {
                        if let img = CoverCache.image(g.id) {
                            Image(uiImage: img).resizable().scaledToFill()
                        } else {
                            theme.card
                        }
                    }
                    .frame(width: 96, height: 96).clipped().cornerRadius(10)
                }
            }
            Text("HEN Companion").font(.caption).foregroundColor(theme.muted)
        }
        .padding(18)
        .frame(width: 5 * 96 + 4 * 8 + 36)
        .background(theme.bg)
    }
}

struct GameDetailView: View {
    @EnvironmentObject var app: AppModel
    let gameId: String
    @State private var confirmLaunch = false
    @State private var launching = false

    private var game: GameTitle? { app.game(gameId) }
    private var trophySet: TrophyData.TrophySet? { TrophyData.findForTitleId(app.trophies.sets, gameId) }

    var body: some View {
        ScrollView {
            if let g = game {
                VStack(spacing: 14) {
                    CoverView(id: g.id).frame(maxWidth: 260).cornerRadius(18)
                    Text(g.name).font(.title2.bold()).multilineTextAlignment(.center).foregroundColor(app.theme.text)
                    Text(g.id).font(.subheadline).foregroundColor(app.theme.muted)

                    HStack(spacing: 10) {
                        launchButton(g)
                        SecondaryButton(title: app.favorites.contains(g.id) ? L("Убрать из избранного", "Remove from favorites") : L("В избранное", "Add to favorites"),
                                        icon: app.favorites.contains(g.id) ? "star.fill" : "star") {
                            app.toggleFavorite(g.id)
                        }
                    }

                    NavigationLink { GamePluginsView(gameId: g.id) } label: { pluginsCard }
                        .buttonStyle(.plain)

                    Card {
                        VStack(spacing: 8) {
                            if g.dbOnly == true { KeyValueRow(key: L("Статус", "Status"), value: L("есть в базе, файлов игры на консоли нет", "in the database, but the game files are not on the console")) }
                            if !g.version.isEmpty { KeyValueRow(key: L("Версия", "Version"), value: g.version) }
                            if !g.category.isEmpty { KeyValueRow(key: L("Категория", "Category"), value: g.category) }
                            if g.sizeBytes > 0 { KeyValueRow(key: L("Базовый пакет", "Base package"), value: formatBytes(g.sizeBytes)) }
                            if g.patchSizeBytes > 0 { KeyValueRow(key: L("Патч", "Patch"), value: formatBytes(g.patchSizeBytes)) }
                            if g.dlcSizeBytes > 0 { KeyValueRow(key: "DLC (\(g.dlcCount))", value: formatBytes(g.dlcSizeBytes)) }
                            if g.displaySize > 0 { KeyValueRow(key: L("Всего", "Total"), value: formatBytes(g.displaySize)) }
                            let secs = app.monitoredSeconds(g.id)
                            KeyValueRow(key: L("Время (отслеживается приложением)", "Time (tracked by the app)"), value: secs > 0 ? formatDuration(secs) : L("нет данных", "no data"))
                        }
                    }

                    if let t = trophySet {
                        Card {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L("Трофеи", "Trophies")).font(.headline).foregroundColor(app.theme.text)
                                ProgressView(value: Double(t.progress) / 100)
                                Text(L("\(t.unlocked) из \(t.total) · \(t.progress)%", "\(t.unlocked) of \(t.total) · \(t.progress)%")).font(.subheadline).foregroundColor(app.theme.muted)
                                NavigationLink { TrophySetDetailView(setId: t.id) } label: {
                                    Text(L("Открыть список трофеев", "Open trophy list")).foregroundColor(app.theme.accent)
                                }
                            }
                        }
                    }

                    PrimaryButton(title: app.backupBusy ? L("Копирую…", "Copying…") : L("Резервная копия сохранений", "Back up saves"), icon: "externaldrive.fill.badge.timemachine") {
                        Task { await app.backupSaves(titleId: g.id) }
                    }
                    Text(L("Копии сохраняются в приложении «Файлы» → HEN Companion → Backups.", "Backups are stored in the Files app → HEN Companion → Backups."))
                        .font(.caption).foregroundColor(app.theme.muted)
                }
                .padding()
            } else {
                NotConnectedView(text: L("Игра не найдена в библиотеке", "Game not found in the library"))
            }
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Игра", "Game"))
        .navigationBarTitleDisplayMode(.inline)
        .task { if app.connected && app.mods.isEmpty { await app.loadMods() } }
        .confirmationDialog(confirmTitle, isPresented: $confirmLaunch, titleVisibility: .visible) {
            Button(confirmButton) {
                if let g = game {
                    launching = true
                    Task { await app.launch(g); launching = false }
                }
            }
            Button(L("Отмена", "Cancel"), role: .cancel) {}
        } message: { Text(confirmMessage) }
    }

    private var currentId: String { app.payload?.titleId ?? "" }

    private var pluginsCard: some View {
        let all = app.mods.filter { $0.kind == "plugins" }
        let active = all.filter { $0.isActive(for: gameId) }.count
        return Card {
            HStack(spacing: 12) {
                Image(systemName: "puzzlepiece.extension.fill").foregroundColor(app.theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("Плагины", "Plugins")).font(.headline).foregroundColor(app.theme.text)
                    Text(all.isEmpty ? L("Включение и выключение для этой игры", "Enable or disable for this game")
                                     : L("Включено \(active) из \(all.count)", "\(active) of \(all.count) enabled"))
                        .font(.caption).foregroundColor(app.theme.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundColor(app.theme.muted)
            }
        }
    }

    private func launchButton(_ g: GameTitle) -> some View {
        let switching = !currentId.isEmpty && currentId != g.id
        let already = currentId == g.id
        return PrimaryButton(title: launching ? L("Запускаю…", "Launching…") : (already ? L("Уже запущена", "Already running") : (switching ? L("Переключить", "Switch") : L("Открыть", "Open"))),
                             icon: switching ? "arrow.left.arrow.right" : "play.fill") {
            if app.payload == nil { app.showToast(L("Нужен активный payload (Ещё → Система)", "An active payload is required (More → System)")); return }
            if already { app.showToast(L("Эта игра уже запущена", "This game is already running")); return }
            confirmLaunch = true
        }
    }

    private var confirmTitle: String {
        let cur = currentId
        if !cur.isEmpty && cur != gameId { return L("Переключить игру?", "Switch game?") }
        return L("Открыть игру на PS4?", "Open the game on the PS4?")
    }
    private var confirmButton: String {
        let cur = currentId
        return (!cur.isEmpty && cur != gameId) ? L("Закрыть текущую и открыть", "Close current and open") : L("Открыть", "Open")
    }
    private var confirmMessage: String {
        let cur = currentId
        if !cur.isEmpty && cur != gameId {
            return L("Сейчас запущена «\(app.gameName(cur))». Она будет закрыта, затем откроется «\(game?.name ?? gameId)». Несохранённый прогресс будет потерян.", "“\(app.gameName(cur))” is running now. It will be closed and then “\(game?.name ?? gameId)” will open. Unsaved progress will be lost.")
        }
        return L("Будет запущена «\(game?.name ?? gameId)».", "“\(game?.name ?? gameId)” will be launched.")
    }
}

private extension ModItem {
    /// Загрузится ли плагин в этой игре: он в [default] или в секции игры.
    func isActive(for gameId: String) -> Bool {
        !isRenamedOff && (scopes.contains("default") || scopes.contains(gameId.lowercased()))
    }
}

struct GamePluginsView: View {
    @EnvironmentObject var app: AppModel
    let gameId: String
    @State private var excluding: ModItem?

    private var plugins: [ModItem] {
        app.mods.filter { $0.kind == "plugins" }.sorted { $0.baseName.lowercased() < $1.baseName.lowercased() }
    }

    var body: some View {
        let all = plugins
        let active = all.filter { $0.isActive(for: gameId) }
        let inactive = all.filter { !$0.isActive(for: gameId) }
        return List {
            if app.modsLoading { ProgressView(L("Читаю…", "Reading…")).listRowBackground(app.theme.card) }
            if !app.connected { note(L("Подключитесь к PS4 на вкладке «Главная».", "Connect to your PS4 on the Home tab.")) }
            if !app.modsStatus.isEmpty && !app.modsLoading { note(app.modsStatus) }
            if all.isEmpty && app.connected && !app.modsLoading && app.modsStatus.isEmpty {
                note(L("Плагинов нет. Положите файлы .prx в /data/GoldHEN/plugins.", "No plugins. Put .prx files into /data/GoldHEN/plugins."))
            }
            if !active.isEmpty {
                Section(L("Активны (\(active.count))", "Enabled (\(active.count))")) { ForEach(active) { row($0) } }
            }
            if !inactive.isEmpty {
                Section(L("Не активны (\(inactive.count))", "Disabled (\(inactive.count))")) { ForEach(inactive) { row($0) } }
            }
            Section {} footer: {
                Text(L("Изменения записываются в plugins.ini (копия — plugins.ini.bak) и действуют после перезапуска игры. В настройках GoldHEN должен быть включён загрузчик плагинов (Plugins Loader).", "Changes are written to plugins.ini (backup: plugins.ini.bak) and apply after the game is restarted. The Plugins Loader must be enabled in GoldHEN settings."))
            }
        }
        .scrollContentBackground(.hidden)
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Плагины", "Plugins"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await app.loadMods() }
        .task { if app.connected { await app.loadMods() } }
        .confirmationDialog(L("Выключить для этой игры?", "Disable for this game?"),
                            isPresented: Binding(get: { excluding != nil }, set: { if !$0 { excluding = nil } }),
                            titleVisibility: .visible) {
            Button(L("Выключить", "Disable"), role: .destructive) {
                if let m = excluding { set(m, false) }
                excluding = nil
            }
            Button(L("Отмена", "Cancel"), role: .cancel) { excluding = nil }
        } message: {
            Text(L("Плагин включён для всех игр. Приложение уберёт его из [default] и пропишет отдельно каждой другой игре из библиотеки. Для игр, установленных позже, его придётся включать вручную.", "This plugin is enabled for all games. The app will remove it from [default] and add it to every other game in the library. For games installed later you will have to enable it manually."))
        }
    }

    private func row(_ m: ModItem) -> some View {
        let on = m.isActive(for: gameId)
        let everywhere = m.scopes.contains("default")
        let subtitle = !on ? L("Выключен для этой игры", "Disabled for this game")
            : (everywhere ? L("Включён для всех игр", "Enabled for all games") : L("Включён для этой игры", "Enabled for this game"))
        return Toggle(isOn: Binding(get: { on }, set: { value in
            if !value && everywhere { excluding = m } else { set(m, value) }
        })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(m.baseName).foregroundColor(app.theme.text)
                Text(subtitle).font(.caption).foregroundColor(app.theme.muted)
            }
        }
        .disabled(app.modsBusy || app.modsLoading || !app.connected)
        .listRowBackground(app.theme.card)
    }

    private func set(_ m: ModItem, _ enabled: Bool) {
        Task { await app.setMod(m, enabled: enabled, game: gameId) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundColor(app.theme.muted).listRowBackground(app.theme.card)
    }
}
