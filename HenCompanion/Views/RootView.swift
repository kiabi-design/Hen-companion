import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppModel
    @State private var tab = 0

    private let items: [(String, String)] = [
        ("Главная", "house.fill"),
        ("Библиотека", "square.grid.2x2.fill"),
        ("Трофеи", "trophy.fill"),
        ("Захваты", "photo.on.rectangle"),
        ("Payload'ы", "bolt.fill"),
        ("Ещё", "ellipsis.circle.fill")
    ]

    var body: some View {
        ZStack {
            page(0) { HomeView() }
            page(1) { LibraryView() }
            page(2) { TrophiesView() }
            page(3) { CapturesView() }
            page(4) { PayloadsView() }
            page(5) { MoreView() }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { tabBar }
        .background(app.theme.bg.ignoresSafeArea())
        .tint(app.theme.accent)
        .preferredColorScheme(.dark)
        .overlay(ToastOverlay())
        .task {
            if !app.ip.isEmpty && !app.connected { await app.connect() }
        }
    }

    private func page<C: View>(_ index: Int, @ViewBuilder _ content: () -> C) -> some View {
        NavigationStack { content() }
            .opacity(tab == index ? 1 : 0)
            .allowsHitTesting(tab == index)
            .accessibilityHidden(tab != index)
            .zIndex(tab == index ? 1 : 0)
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(0..<items.count, id: \.self) { i in
                Button { tab = i } label: {
                    VStack(spacing: 3) {
                        Image(systemName: items[i].1).font(.system(size: 20))
                        Text(items[i].0).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundColor(tab == i ? app.theme.accent : app.theme.muted)
                }
            }
        }
        .padding(.horizontal, 4)
        .background(app.theme.card.opacity(0.97).ignoresSafeArea(edges: .bottom))
        .overlay(Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5), alignment: .top)
    }
}

struct MoreView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        List {
            Section {
                NavigationLink { FilesView() } label: { Label("Файлы PS4 (FTP)", systemImage: "folder.fill") }
                NavigationLink { ModsView() } label: { Label("Моды, плагины и читы", systemImage: "puzzlepiece.extension.fill") }
                NavigationLink { InstallView() } label: { Label("Установка .pkg", systemImage: "square.and.arrow.down.fill") }
                NavigationLink { SystemView() } label: { Label("Система и температура", systemImage: "thermometer.medium") }
            }
            Section {
                NavigationLink { LogView() } label: { Label("Журнал и технический отчёт", systemImage: "doc.text.fill") }
                NavigationLink { SettingsView() } label: { Label("Настройки", systemImage: "gearshape.fill") }
            }
        }
        .listRowBackground(app.theme.card)
        .scrollContentBackground(.hidden)
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Ещё")
    }
}
