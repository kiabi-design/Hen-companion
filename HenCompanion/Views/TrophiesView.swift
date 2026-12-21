import SwiftUI

struct TrophiesView: View {
    @EnvironmentObject var app: AppModel
    @State private var search = ""

    private var sets: [TrophyData.TrophySet] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return app.trophies.sets }
        return app.trophies.sets.filter { $0.name.lowercased().contains(q) || $0.titleId.lowercased().contains(q) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if app.trophiesLoading { ProgressView("Читаю трофеи…") }
                if !app.trophyStatus.isEmpty && !app.trophiesLoading {
                    Text(app.trophyStatus).font(.subheadline).foregroundColor(app.theme.muted)
                }
                if app.trophies.schemaRecognized {
                    if let t = app.trophiesUpdated {
                        Text((app.connected ? "Обновлено: " : "Офлайн · сохранено: ") + TrophiesView.stamp(t))
                            .font(.caption).foregroundColor(app.theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    summary
                    recent
                    SectionTitle("Игры (\(sets.count))")
                    ForEach(sets) { s in
                        NavigationLink { TrophySetDetailView(setId: s.id) } label: { setRow(s) }
                            .buttonStyle(.plain)
                    }
                } else if !app.trophiesLoading {
                    NotConnectedView(text: app.connected
                                     ? "Трофеи не найдены. Потяните вниз, чтобы прочитать снова."
                                     : "Подключитесь к PS4, чтобы увидеть трофеи.")
                }
            }
            .padding()
            .hidesTabBarOnScroll()
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Трофеи")
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Игра")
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
        case 1: return "Платина"
        case 2: return "Золото"
        case 3: return "Серебро"
        case 4: return "Бронза"
        default: return "—"
        }
    }

    private var summary: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Всего получено").font(.caption).foregroundColor(app.theme.muted)
                Text("\(app.trophies.totalUnlocked) из \(app.trophies.totalTrophies)")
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
            SectionTitle("Последние достижения")
            if list.isEmpty {
                Text("Пока нет полученных трофеев").font(.subheadline).foregroundColor(app.theme.muted)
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
                        Text(r.item.unlockTime.isEmpty ? "без даты" : r.item.unlockTime)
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
                    Text("\(s.unlocked) из \(s.total) · \(s.progress)% · осталось \(s.missing)")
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
                    Text("\(s.unlocked) из \(s.total) · \(s.progress)%").foregroundColor(app.theme.muted)
                    if !s.lastUnlocked.isEmpty {
                        Text("Последний: \(s.lastUnlocked)").font(.caption).foregroundColor(app.theme.muted)
                    }
                    Picker("Фильтр", selection: $filter) {
                        Text("Все").tag(0); Text("Получены").tag(1); Text("Не получены").tag(2)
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
                                            Text("Скрытый трофей — показан по вашему запросу")
                                                .font(.caption2).foregroundColor(app.theme.warn)
                                        }
                                    } else {
                                        Text("Скрытый трофей").font(.subheadline.weight(.semibold)).foregroundColor(app.theme.text)
                                        Text("Нажмите, чтобы показать (как «квадрат» на PS4)")
                                            .font(.caption).foregroundColor(app.theme.muted)
                                    }
                                    if it.unlocked {
                                        Text(it.unlockTime.isEmpty ? "дата не сохранена на консоли" : it.unlockTime)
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
                        Text("Для этой игры база не содержит списка отдельных трофеев.")
                            .font(.footnote).foregroundColor(app.theme.muted)
                    }
                }
                .padding()
            }
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Трофеи игры")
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
