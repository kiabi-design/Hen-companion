import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        TabView {
            NavigationStack { HomeView() }
                .tabItem { Label("Главная", systemImage: "house.fill") }
            NavigationStack { LibraryView() }
                .tabItem { Label("Библиотека", systemImage: "square.grid.2x2.fill") }
            NavigationStack { TrophiesView() }
                .tabItem { Label("Трофеи", systemImage: "trophy.fill") }
            NavigationStack { CapturesView() }
                .tabItem { Label("Захваты", systemImage: "photo.on.rectangle") }
            NavigationStack { MoreView() }
                .tabItem { Label("Ещё", systemImage: "ellipsis.circle.fill") }
        }
        .tint(app.theme.accent)
        .preferredColorScheme(.dark)
        .overlay(ToastOverlay())
        .task {
            if !app.ip.isEmpty && !app.connected { await app.connect() }
        }
    }
}

struct MoreView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        List {
            Section {
                NavigationLink { FilesView() } label: { Label("Файлы PS4 (FTP)", systemImage: "folder.fill") }
                NavigationLink { ModsView() } label: { Label("Моды, плагины и читы", systemImage: "puzzlepiece.extension.fill") }
                NavigationLink { InstallView() } label: { Label("Установка .pkg и payload", systemImage: "square.and.arrow.down.fill") }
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
