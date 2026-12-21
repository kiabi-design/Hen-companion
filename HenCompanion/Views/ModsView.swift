import SwiftUI

struct ModsView: View {
    @EnvironmentObject var app: AppModel
    @State private var pending: (ModGroup, Bool)?

    var body: some View {
        List {
            if app.modsLoading { ProgressView("Читаю…") }
            if !app.modsStatus.isEmpty && !app.modsLoading {
                Text(app.modsStatus).foregroundColor(app.theme.muted)
            }
            ForEach(app.modGroups) { g in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(g.name).foregroundColor(app.theme.text)
                        Text("\(kindName(g.kind)) · файлов: \(g.items.count)").font(.caption).foregroundColor(app.theme.muted)
                        Text(g.subtitle).font(.caption2).foregroundColor(app.theme.muted).lineLimit(1)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { g.allEnabled }, set: { pending = (g, $0) }))
                        .labelsHidden()
                }
            }
            Section { Text("Выключение переименовывает файл в .disabled. Ничего не скачивается из интернета.")
                .font(.caption).foregroundColor(app.theme.muted) }
        }
        .listRowBackground(app.theme.card)
        .scrollContentBackground(.hidden)
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Моды и плагины")
        .refreshable { await app.loadMods() }
        .task { if app.mods.isEmpty && app.connected { await app.loadMods() } }
        .confirmationDialog("Подтвердите", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible) {
            if let p = pending {
                Button(p.1 ? "Включить" : "Выключить") {
                    Task { await app.setMods(p.0, enabled: p.1) }
                    pending = nil
                }
            }
            Button("Отмена", role: .cancel) { pending = nil }
        } message: {
            Text(pending.map { "\($0.1 ? "Включить" : "Выключить") «\($0.0.name)»?" } ?? "")
        }
    }

    private func kindName(_ k: String) -> String {
        switch k {
        case "plugins": return "Плагин"
        case "cheats": return "Чит"
        default: return "Патч/мод"
        }
    }
}
