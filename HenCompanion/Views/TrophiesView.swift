import SwiftUI

struct TrophiesView: View {
    @EnvironmentObject var app: AppModel
    @State private var search = ""

    private var sets: [TrophyData.TrophySet] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return app.trophies.sets }
        return app.trophies.sets.filter { $0.name.lowercased().contains(q) || $0.name.lowercased().contains(q) || $0.titleId.lowercased().contains(q) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if app.trophiesLoading { ProgressView(L("Читаю трофеи…", "Reading trophies…")) }
                if !app.trophyStatus.isEmpty && !app.trophiesLoading {
                    Text(app.trophyStatus).font(.subheadline).foregroundColor(app.theme.muted)
                }
                if app.trophies.schemaRecognized {
                    if let t = app.trophiesUpdated {
                        Text((app.connected ? L("Обновлено: ", "Updated: ") : L("Офлайн · сохранено: ", "Offline · saved: ")) + TrophiesView.stamp(t))
                            .font(.caption).foregroundColor(app.theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    summary
                    recent
                    SectionTitle(L("Игры (\(sets.count))", "Games (\(sets.count))"))
                    ForEach(sets) { s in
                        NavigationLink { TrophySetDetailView(setId: s.id) } label: { setRow(s) }
                            .buttonStyle(.plain)
                    }
                } else if !app.trophiesLoading {
                    NotConnectedView(text: app.connected
                                     ? L("Трофеи не найдены. Потяните вниз, чтобы прочитать снова.", "No trophies found. Pull down to read again.")
                                     : L("Подключитесь к PS4, чтобы увидеть трофеи.", "Connect to your PS4 to see trophies."))
                }
            }
            .padding()
            .hidesTabBarOnScroll()
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Трофеи", "Trophies"))
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: L("Игра", "Game"))
        .refreshable { await app.loadTrophies() }
        .task { if app.trophies.sets.isEmpty && app.connected { await app.loadTrophies() } }
    }

    static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "dd.MM.yyyy HH:mm"
        return f.string(from: d)
    }

    private func gradeColor(_ g: Int) -> Color {
        switch g {
        case 1: return Color(hex: 0x9FD6FF)
        case 2: return Color(hex: 0xFFC83D)
        case 3: return Color(hex: 0xC4CCD6)
        case 4: return Color(hex: 0xD1873C)
        default: return .gray
        }
    }
    private func gradeName(_ g: Int) -> String {
        switch g {
        case 1: return L("Платина", "Platinum")
        case 2: return L("Золото", "Gold")
        case 3: return L("Серебро", "Silver")
        case 4: return L("Бронза", "Bronze")
        default: return "—"
        }
    }

    private var summary: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("Всего получено", "Total earned")).font(.caption).foregroundColor(app.theme.muted)
                Text(L("\(app.trophies.totalUnlocked) из \(app.trophies.totalTrophies)", "\(app.trophies.totalUnlocked) of \(app.trophies.totalTrophies)"))
                    .font(.title.bold()).foregroundColor(app.theme.text)
                HStack {
                    ForEach(1...4, id: \.self) { g in
                        VStack(spacing: 3) {
                            Image(systemName: "trophy.fill").foregroundColor(gradeColor(g))
                            Text("\(app.trophies.gradeUnlocked[g])").font(.headline).foregroundColor(app.theme.text)
                            Text(gradeName(g)).font(.caption2).foregroundColor(app.theme.muted)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    private var recent: some View {
        let list = TrophyData.recentUnlocks(app.trophies.sets, limit: 6)
        return VStack(spacing: 8) {
            SectionTitle(L("Последние достижения", "Recent achievements"))
            if list.isEmpty {
                Text(L("Пока нет полученных трофеев", "No trophies earned yet")).font(.subheadline).foregroundColor(app.theme.muted)
            }
            ForEach(list) { r in
                Card {
                    HStack(spacing: 10) {
                        Image(systemName: "trophy.fill").foregroundColor(gradeColor(r.item.grade))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.item.name).font(.subheadline.weight(.semibold)).foregroundColor(app.theme.text)
                            Text(r.set.name).font(.caption).foregroundColor(app.theme.muted)
                        }
                        Spacer()
                        Text(r.item.unlockTime.isEmpty ? L("без даты", "no date") : r.item.unlockTime)
                            .font(.caption2).foregroundColor(app.theme.muted)
                    }
                }
            }
        }
    }

    private func setRow(_ s: TrophyData.TrophySet) -> some View {
        Card {
            HStack(spacing: 12) {
                if !s.titleId.isEmpty { CoverView(id: s.titleId).frame(width: 52, height: 52).cornerRadius(8) }
                VStack(alignment: .leading, spacing: 5) {
                    Text(s.name).font(.subheadline.weight(.semibold)).foregroundColor(app.theme.text).lineLimit(2)
                    ProgressView(value: Double(s.progress) / 100)
                    Text(L("\(s.unlocked) из \(s.total) · \(s.progress)% · осталось \(s.missing)", "\(s.unlocked) of \(s.total) · \(s.progress)% · \(s.missing) left"))
                        .font(.caption).foregroundColor(app.theme.muted)
                }
                if s.isPlatinumEarned {
                    Image(systemName: "crown.fill").foregroundColor(gradeColor(1))
                }
            }
        }
    }
}

struct TrophySetDetailView: View {
    @EnvironmentObject var app: AppModel
    let setId: UUID
    @State private var filter = 0 // 0 все, 1 получены, 2 не получены
    @State private var revealed = Set<UUID>()
    @AppStorage("reveal_hidden") private var revealAll = false

    private func isShown(_ it: TrophyData.Item) -> Bool {
        return !it.hidden || it.unlocked || revealAll || revealed.contains(it.uid)
    }

    private var set: TrophyData.TrophySet? { app.trophies.sets.first { $0.id == setId } }

    private func gradeColor(_ g: Int) -> Color {
        switch g {
        case 1: return Color(hex: 0x9FD6FF)
        case 2: return Color(hex: 0xFFC83D)
        case 3: return Color(hex: 0xC4CCD6)
        case 4: return Color(hex: 0xD1873C)
        default: return .gray
        }
    }

    var body: some View {
        ScrollView {
            if let s = set {
                LazyVStack(spacing: 12) {
                    if !s.titleId.isEmpty { CoverView(id: s.titleId).frame(width: 110).cornerRadius(14) }
                    Text(s.name).font(.title3.bold()).multilineTextAlignment(.center).foregroundColor(app.theme.text)
                    ProgressView(value: Double(s.progress) / 100)
                    Text(L("\(s.unlocked) из \(s.total) · \(s.progress)%", "\(s.unlocked) of \(s.total) · \(s.progress)%")).foregroundColor(app.theme.muted)
                    if !s.lastUnlocked.isEmpty {
                        Text(L("Последний: \(s.lastUnlocked)", "Latest: \(s.lastUnlocked)")).font(.caption).foregroundColor(app.theme.muted)
                    }
                    Picker(L("Фильтр", "Filter"), selection: $filter) {
                        Text(L("Все", "All")).tag(0); Text(L("Получены", "Earned")).tag(1); Text(L("Не получены", "Not earned")).tag(2)
                    }.pickerStyle(.segmented)

                    ForEach(s.items.filter { filter == 0 || (filter == 1 && $0.unlocked) || (filter == 2 && !$0.unlocked) }) { it in
                        Card {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: it.unlocked ? "trophy.fill" : (it.hidden && !isShown(it) ? "eye.slash.fill" : "trophy"))
                                    .foregroundColor(it.unlocked ? gradeColor(it.grade) : app.theme.muted)
                                VStack(alignment: .leading, spacing: 3) {
                                    if isShown(it) {
                                        Text(it.name).font(.subheadline.weight(.semibold)).foregroundColor(app.theme.text)
                                        if !it.description.isEmpty {
                                            Text(it.description).font(.caption).foregroundColor(app.theme.muted)
                                        }
                                        if it.hidden && !it.unlocked {
                                            Text(L("Скрытый трофей — показан по вашему запросу", "Hidden trophy — shown at your request"))
                                                .font(.caption2).foregroundColor(app.theme.warn)
                                        }
                                    } else {
                                        Text(L("Скрытый трофей", "Hidden trophy")).font(.subheadline.weight(.semibold)).foregroundColor(app.theme.text)
                                        Text(L("Нажмите, чтобы показать (как «квадрат» на PS4)", "Tap to reveal (like “square” on PS4)"))
                                            .font(.caption).foregroundColor(app.theme.muted)
                                    }
                                    if it.unlocked {
                                        Text(it.unlockTime.isEmpty ? L("дата не сохранена на консоли", "date not saved on the console") : it.unlockTime)
                                            .font(.caption2)
                                            .foregroundColor(it.unlockTime.isEmpty ? app.theme.muted : app.theme.good)
                                    }
                                }
                                Spacer()
                            }
                        }
                        .opacity(it.unlocked ? 1 : 0.7)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if it.hidden && !it.unlocked && !revealAll {
                                if revealed.contains(it.uid) { revealed.remove(it.uid) } else { revealed.insert(it.uid) }
                            }
                        }
                    }
                    if s.items.isEmpty {
                        Text(L("Для этой игры база не содержит списка отдельных трофеев.", "The database has no list of individual trophies for this game."))
                            .font(.footnote).foregroundColor(app.theme.muted)
                    }
                }
                .padding()
            }
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Трофеи игры", "Game trophies"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { revealAll.toggle() } label: {
                    Image(systemName: revealAll ? "eye.fill" : "eye.slash")
                }
            }
        }
    }
}
