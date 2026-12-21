import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var app: AppModel
    @State private var tab = 0
    @State private var visited: Set<Int> = [0]
    @StateObject private var bar = TabBarState()
    @Namespace private var selection

    private let items: [(String, String)] = [
        ("Главная", "house.fill"),
        ("Библиотека", "square.grid.2x2.fill"),
        ("Трофеи", "trophy.fill"),
        ("Захваты", "photo.on.rectangle"),
        ("Payload'ы", "bolt.fill"),
        ("Ещё", "ellipsis.circle.fill")
    ]

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                page(0) { HomeView() }
                page(1) { LibraryView() }
                page(2) { TrophiesView() }
                page(3) { CapturesView() }
                page(4) { PayloadsView() }
                page(5) { MoreView() }
            }
            tabBar
        }
        .environmentObject(bar)
        .background(app.theme.bg.ignoresSafeArea())
        .tint(app.theme.accent)
        .preferredColorScheme(.dark)
        // Перетаскивание файлов из «Файлов» и других приложений.
        .onDrop(of: [.data, .item], isTargeted: nil) { providers in
            app.receiveDrop(providers)
            return true
        }
        .sheet(item: $app.incomingPkg) { pkg in
            NavigationStack { InstallView(initialPkg: pkg.url) }
                .environmentObject(app)
                .environmentObject(bar)
                .preferredColorScheme(.dark)
                .onDisappear { removeTemporaryCopy(pkg.url) }
        }
        .overlay(UpdateOverlay())
        .overlay(ToastOverlay())
        .task { await app.checkForUpdate(manual: false) }
        .task {
            if !app.ip.isEmpty && !app.connected { await app.connect() }
        }
    }

    private func page<C: View>(_ index: Int, @ViewBuilder _ content: () -> C) -> some View {
        // Вкладка создаётся только после первого открытия.
        ZStack {
            if visited.contains(index) { NavigationStack { content() } }
        }
            .opacity(tab == index ? 1 : 0)
            .allowsHitTesting(tab == index)
            .accessibilityHidden(tab != index)
            .zIndex(tab == index ? 1 : 0)
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(0..<items.count, id: \.self) { i in
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        visited.insert(i)
                        tab = i
                        bar.hidden = false
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: items[i].1).font(.system(size: 19, weight: .medium))
                        Text(items[i].0).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        if tab == i {
                            Capsule().fill(Color.white.opacity(0.13))
                                .matchedGeometryEffect(id: "selected", in: selection)
                        }
                    }
                    .foregroundColor(tab == i ? app.theme.accent : Color.white.opacity(0.78))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.35), radius: 14, x: 0, y: 6)
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .offset(y: bar.hidden ? 150 : 0)
        .opacity(bar.hidden ? 0 : 1)
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: bar.hidden)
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
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Ещё")
    }
}
