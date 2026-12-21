import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var app: AppModel
    enum Tab: String, CaseIterable, Identifiable {
        case games = "Игры", apps = "Приложения", all = "Все"
        var id: String { rawValue }
    }
    enum SortMode: String, CaseIterable, Identifiable {
        case ps4 = "Как на PS4", name = "По имени", size = "По размеру"
        var id: String { rawValue }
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
                Picker("Раздел", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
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
                                     ? "Библиотека пуста. Потяните вниз или нажмите «Обновить»."
                                     : "Подключитесь к PS4 на вкладке «Главная», чтобы увидеть игры.")
                    if !app.libraryStatus.isEmpty {
                        Text(app.libraryStatus).font(.footnote).foregroundColor(app.theme.warn).multilineTextAlignment(.center)
                    }
                } else {
                    let list = filtered
                    Text("\(list.count) шт.").font(.caption).foregroundColor(app.theme.muted)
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
        .navigationTitle("Библиотека")
        .navigationDestination(for: GameTitle.self) { GameDetailView(gameId: $0.id) }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Название или ID")
        .refreshable { await app.loadLibrary(force: false) }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { onlyFav.toggle() } label: { Image(systemName: onlyFav ? "star.fill" : "star") }
                Menu {
                    Picker("Сортировка", selection: $sort) {
                        ForEach(SortMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Button { Task { await app.loadLibrary(force: false) } } label: { Label("Обновить", systemImage: "arrow.clockwise") }
                    Button { Task { await app.loadLibrary(force: true) } } label: { Label("Обновить полностью", systemImage: "arrow.triangle.2.circlepath") }
                    Button { shareLibrary() } label: { Label("Поделиться библиотекой", systemImage: "square.and.arrow.up") }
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
            Text("Библиотека PS4 — \(name)").font(.title2.bold()).foregroundColor(.white)
            Text("Игр и приложений: \(count)").foregroundColor(theme.muted)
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
                        SecondaryButton(title: app.favorites.contains(g.id) ? "Убрать из избранного" : "В избранное",
                                        icon: app.favorites.contains(g.id) ? "star.fill" : "star") {
                            app.toggleFavorite(g.id)
                        }
                    }

                    Card {
                        VStack(spacing: 8) {
                            if g.dbOnly == true { KeyValueRow(key: "Статус", value: "есть в базе, файлов игры на консоли нет") }
                            if !g.version.isEmpty { KeyValueRow(key: "Версия", value: g.version) }
                            if !g.category.isEmpty { KeyValueRow(key: "Категория", value: g.category) }
                            if g.sizeBytes > 0 { KeyValueRow(key: "Базовый пакет", value: formatBytes(g.sizeBytes)) }
                            if g.patchSizeBytes > 0 { KeyValueRow(key: "Патч", value: formatBytes(g.patchSizeBytes)) }
                            if g.dlcSizeBytes > 0 { KeyValueRow(key: "DLC (\(g.dlcCount))", value: formatBytes(g.dlcSizeBytes)) }
                            if g.displaySize > 0 { KeyValueRow(key: "Всего", value: formatBytes(g.displaySize)) }
                            let secs = app.monitoredSeconds(g.id)
                            KeyValueRow(key: "Время (отслеживается приложением)", value: secs > 0 ? formatDuration(secs) : "нет данных")
                        }
                    }

                    if let t = trophySet {
                        Card {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Трофеи").font(.headline).foregroundColor(app.theme.text)
                                ProgressView(value: Double(t.progress) / 100)
                                Text("\(t.unlocked) из \(t.total) · \(t.progress)%").font(.subheadline).foregroundColor(app.theme.muted)
                                NavigationLink { TrophySetDetailView(setId: t.id) } label: {
                                    Text("Открыть список трофеев").foregroundColor(app.theme.accent)
                                }
                            }
                        }
                    }

                    PrimaryButton(title: app.backupBusy ? "Копирую…" : "Резервная копия сохранений", icon: "externaldrive.fill.badge.timemachine") {
                        Task { await app.backupSaves(titleId: g.id) }
                    }
                    Text("Копии сохраняются в приложении «Файлы» → HEN Companion → Backups.")
                        .font(.caption).foregroundColor(app.theme.muted)
                }
                .padding()
            } else {
                NotConnectedView(text: "Игра не найдена в библиотеке")
            }
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Игра")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(confirmTitle, isPresented: $confirmLaunch, titleVisibility: .visible) {
            Button(confirmButton) {
                if let g = game {
                    launching = true
                    Task { await app.launch(g); launching = false }
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: { Text(confirmMessage) }
    }

    private var currentId: String { app.payload?.titleId ?? "" }

    private func launchButton(_ g: GameTitle) -> some View {
        let switching = !currentId.isEmpty && currentId != g.id
        let already = currentId == g.id
        return PrimaryButton(title: launching ? "Запускаю…" : (already ? "Уже запущена" : (switching ? "Переключить" : "Открыть")),
                             icon: switching ? "arrow.left.arrow.right" : "play.fill") {
            if app.payload == nil { app.showToast("Нужен активный payload (Ещё → Система)"); return }
            if already { app.showToast("Эта игра уже запущена"); return }
            confirmLaunch = true
        }
    }

    private var confirmTitle: String {
        let cur = currentId
        if !cur.isEmpty && cur != gameId { return "Переключить игру?" }
        return "Открыть игру на PS4?"
    }
    private var confirmButton: String {
        let cur = currentId
        return (!cur.isEmpty && cur != gameId) ? "Закрыть текущую и открыть" : "Открыть"
    }
    private var confirmMessage: String {
        let cur = currentId
        if !cur.isEmpty && cur != gameId {
            return "Сейчас запущена «\(app.gameName(cur))». Она будет закрыта, затем откроется «\(game?.name ?? gameId)». Несохранённый прогресс будет потерян."
        }
        return "Будет запущена «\(game?.name ?? gameId)»."
    }
}
