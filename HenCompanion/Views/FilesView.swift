import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class FilesModel: ObservableObject {
    @Published var path = "/"
    @Published var nodes: [FileNode] = []
    @Published var loading = false
    @Published var error = ""
    @Published var busy = ""
    @Published var progress = 0.0
    @Published var shareItem: ShareItem?
    var ip = ""

    func load() async {
        if ip.isEmpty { error = "Сначала подключитесь к PS4"; return }
        loading = true
        error = ""
        let p = path, target = ip
        do { nodes = try await runBlocking { try ConsoleService.listDirectory(ip: target, path: p) } }
        catch { self.error = shortError(error); nodes = [] }
        loading = false
    }

    func go(_ p: String) async { path = p; await load() }
    func up() async { await go(parentPath(path)) }

    private func withFtp(_ work: @escaping (FtpClient) throws -> Void) async throws {
        let target = ip
        try await runBlocking {
            let f = FtpClient(host: target)
            try f.connect()
            defer { f.close() }
            try work(f)
        }
    }

    func delete(_ n: FileNode) async -> String? {
        do {
            try await withFtp { f in
                let code = try (n.directory ? f.removeDir(n.path) : f.deleteFile(n.path))
                if code >= 400 { throw NetError("Консоль отклонила удаление (код \(code))") }
            }
            await load()
            return nil
        } catch { return shortError(error) }
    }

    func rename(_ n: FileNode, to name: String) async -> String? {
        let dest = joinPath(parentPath(n.path), name)
        do {
            try await withFtp { f in
                let code = try f.rename(from: n.path, to: dest)
                if code >= 400 { throw NetError("Консоль отклонила переименование (код \(code))") }
            }
            await load()
            return nil
        } catch { return shortError(error) }
    }

    func mkdir(_ name: String) async -> String? {
        let dest = joinPath(path, name)
        do {
            try await withFtp { f in
                let code = try f.mkdir(dest)
                if code >= 400 { throw NetError("Консоль отклонила создание папки (код \(code))") }
            }
            await load()
            return nil
        } catch { return shortError(error) }
    }

    func download(_ n: FileNode) async -> String? {
        busy = "Скачиваю \(n.name)…"
        progress = 0
        let target = ip
        let dest = Paths.dir(Paths.caches, "downloads").appendingPathComponent(n.name)
        do {
            try await runBlocking {
                let f = FtpClient(host: target)
                try f.connect()
                defer { f.close() }
                try f.downloadToFile(n.path, dest: dest, progress: { [weak self] r, t in
                    if t > 0 { Task { @MainActor in self?.progress = Double(r) / Double(t) } }
                })
            }
            busy = ""
            shareItem = ShareItem(items: [dest])
            return nil
        } catch { busy = ""; return shortError(error) }
    }

    func upload(_ urls: [URL]) async -> String? {
        let dir = path, target = ip
        for url in urls {
            busy = "Отправляю \(url.lastPathComponent)…"
            progress = 0
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try await runBlocking {
                    let f = FtpClient(host: target)
                    try f.connect()
                    defer { f.close() }
                    try f.upload(remotePath: joinPath(dir, url.lastPathComponent), from: url, progress: { [weak self] s, t in
                        if t > 0 { Task { @MainActor in self?.progress = Double(s) / Double(t) } }
                    })
                }
            } catch { busy = ""; return shortError(error) }
        }
        busy = ""
        await load()
        return nil
    }
}

struct FilesView: View {
    @EnvironmentObject var app: AppModel
    @StateObject private var fm = FilesModel()
    @State private var deleting: FileNode?
    @State private var renaming: FileNode?
    @State private var renameText = ""
    @State private var newFolder = false
    @State private var folderName = ""

    var body: some View {
        List {
            Section {
                Text(fm.path).font(.footnote.monospaced()).foregroundColor(app.theme.accent)
                if fm.path != "/" {
                    Button { Task { await fm.up() } } label: { Label("Наверх", systemImage: "arrow.up.left") }
                }
            }
            if !fm.busy.isEmpty {
                Section { ProgressView(value: fm.progress) { Text(fm.busy) } }
            }
            if !fm.error.isEmpty {
                Section { Text(fm.error).foregroundColor(app.theme.bad) }
            }
            Section {
                ForEach(fm.nodes) { n in
                    Button {
                        if n.directory || n.link { Task { await fm.go(n.path) } }
                        else { Task { if let e = await fm.download(n) { app.showToast(e) } } }
                    } label: {
                        HStack {
                            Image(systemName: n.directory || n.link ? "folder.fill" : "doc.fill")
                                .foregroundColor(n.directory || n.link ? app.theme.accent : app.theme.muted)
                            VStack(alignment: .leading) {
                                Text(n.name).foregroundColor(app.theme.text)
                                Text([n.size >= 0 && !n.directory ? formatBytes(n.size) : "", n.dateLabel]
                                    .filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundColor(app.theme.muted)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { deleting = n } label: { Label("Удалить", systemImage: "trash") }
                        Button { renameText = n.name; renaming = n } label: { Label("Имя", systemImage: "pencil") }.tint(.orange)
                    }
                }
            }
        }
        .listRowBackground(app.theme.card)
        .scrollContentBackground(.hidden)
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Файлы PS4")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await fm.load() }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { folderName = ""; newFolder = true } label: { Image(systemName: "folder.badge.plus") }
                Button {
                    FilePicker.present(multiple: true) { urls in
                        Task {
                            if let e = await fm.upload(urls) { app.showToast(e) }
                            urls.forEach(removeTemporaryCopy)
                        }
                    }
                } label: { Image(systemName: "square.and.arrow.up") }
            }
        }
        .task { fm.ip = app.ip; if fm.nodes.isEmpty { await fm.load() } }
        .alert("Новая папка", isPresented: $newFolder) {
            TextField("Имя", text: $folderName)
            Button("Создать") { Task { if let e = await fm.mkdir(folderName) { app.showToast(e) } } }
            Button("Отмена", role: .cancel) {}
        }
        .alert("Переименовать", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Имя", text: $renameText)
            Button("Переименовать") {
                if let n = renaming { Task { if let e = await fm.rename(n, to: renameText) { app.showToast(e) } } }
                renaming = nil
            }
            Button("Отмена", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let n = deleting, !isBlockedDelete(n.path) {
                Button("Удалить «\(n.name)»", role: .destructive) {
                    Task { if let e = await fm.delete(n) { app.showToast(e) } }
                    deleting = nil
                }
            }
            Button("Отмена", role: .cancel) { deleting = nil }
        } message: { Text(deleteMessage) }
        .sheet(item: $fm.shareItem) { ShareSheet(items: $0.items) }
    }

    private var deleteTitle: String { "Удалить?" }
    private var deleteMessage: String {
        guard let n = deleting else { return "" }
        if isBlockedDelete(n.path) { return "Эта папка защищена, удаление заблокировано." }
        if isCriticalPath(n.path) { return "⚠️ Это системная область. Удаление может сломать консоль! Папки удаляются только пустыми." }
        return "«\(n.name)» будет удалён с консоли без возможности восстановления."
    }
}
