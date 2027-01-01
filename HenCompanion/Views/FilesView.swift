import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

// MARK: - Типы и операции

enum FileFilter: CaseIterable, Identifiable {
    case all, files, photos, folders
    var id: Self { self }
    var title: String {
        switch self {
        case .all: return L("Все", "All")
        case .files: return L("Файлы", "Files")
        case .photos: return L("Фото", "Photos")
        case .folders: return L("Папки", "Folders")
        }
    }
    func matches(_ n: FileNode) -> Bool {
        switch self {
        case .all: return true
        case .files: return !n.directory && !n.link
        case .photos: return !n.directory && !n.link && isImageName(n.name)
        case .folders: return n.directory
        }
    }
}

private func isImageName(_ name: String) -> Bool {
    ["jpg", "jpeg", "png", "gif", "bmp", "heic", "webp"].contains((name as NSString).pathExtension.lowercased())
}

private func isTextName(_ name: String) -> Bool {
    ["txt", "ini", "cfg", "conf", "json", "xml", "shn", "mc4", "log", "md", "lua", "js", "html", "css", "yml", "yaml", "csv", "sh", "py"]
        .contains((name as NSString).pathExtension.lowercased())
}

private func isValidName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\r") && !name.contains("\n")
}

/// Удаление папки вместе с содержимым разрешено только внутри /data и на USB.
private func allowsRecursiveDelete(_ path: String) -> Bool {
    let p = path.lowercased()
    if p == "/data/goldhen" || isBlockedDelete(path) { return false }
    if p.hasPrefix("/data/") { return true }
    return p.range(of: "^/mnt/usb[0-9]/.+", options: .regularExpression) != nil
}

final class CancelFlag {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

struct TextDocument: Identifiable {
    let id = UUID()
    let node: FileNode
    let text: String
    let encoding: String.Encoding
    let bom: Data
    let crlf: Bool

    static let maxBytes = 1024 * 1024

    init(node: FileNode, data: Data) throws {
        let body: Data
        var bom = Data()
        var encoding = String.Encoding.utf8
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { bom = Data([0xEF, 0xBB, 0xBF]) }
        else if data.starts(with: [0xFF, 0xFE]) { bom = Data([0xFF, 0xFE]); encoding = .utf16LittleEndian }
        else if data.starts(with: [0xFE, 0xFF]) { bom = Data([0xFE, 0xFF]); encoding = .utf16BigEndian }
        body = Data(data.dropFirst(bom.count))
        guard let text = String(data: body, encoding: encoding), !text.contains("\0") else {
            throw NetError(L("Это бинарный файл или неизвестная кодировка — редактирование испортит его", "This is a binary file or an unknown encoding — editing would corrupt it"))
        }
        self.node = node
        self.text = text
        self.encoding = encoding
        self.bom = bom
        self.crlf = text.contains("\r\n")
    }

    func encode(_ newText: String) throws -> Data {
        var s = newText.replacingOccurrences(of: "\r\n", with: "\n")
        if crlf { s = s.replacingOccurrences(of: "\n", with: "\r\n") }
        guard let body = s.data(using: encoding) else {
            throw NetError(L("Не удалось закодировать текст", "Could not encode the text"))
        }
        return bom + body
    }
}

struct ImagePreview: Identifiable {
    let id = UUID()
    let name: String
    let url: URL
}

/// Блокирующие операции. Вызывать только внутри runBlocking.
private enum FtpFileOps {
    static func check(_ code: Int, _ what: String) throws {
        if code < 0 || code >= 400 { throw NetError("\(what) (\(L("код", "code")) \(code))") }
    }

    /// Сначала пишем во временный файл и сверяем его, и только потом заменяем оригинал.
    static func safeWrite(_ f: FtpClient, path: String, data: Data) throws {
        let tmp = path + ".hc-tmp"
        let bak = path + ".hc-bak"
        do {
            try f.upload(remotePath: tmp, data: data)
            let back = try f.download(tmp, maxBytes: data.count + 1024)
            if back != data { throw NetError(L("Проверка записи не прошла, оригинал не тронут", "Write verification failed, the original is untouched")) }
            try check(try f.rename(from: path, to: bak), L("Не удалось заменить файл", "Could not replace the file"))
        } catch {
            _ = try? f.deleteFile(tmp)
            throw error
        }
        do {
            try check(try f.rename(from: tmp, to: path), L("Не удалось заменить файл", "Could not replace the file"))
        } catch {
            _ = try? f.rename(from: bak, to: path)
            throw error
        }
        _ = try? f.deleteFile(bak)
    }

    static func removeTree(_ f: FtpClient, path: String, depth: Int = 0) throws {
        if depth > 20 { throw NetError(L("Слишком глубокая вложенность", "Folders are nested too deeply")) }
        for e in try f.listEntries(path) {
            let child = joinPath(path, e.name)
            if e.directory && !e.link { try removeTree(f, path: child, depth: depth + 1) }
            else { try check(try f.deleteFile(child), L("Не удалён \(e.name)", "Could not delete \(e.name)")) }
        }
        try check(try f.removeDir(path), L("Не удалена папка \(path)", "Could not delete folder \(path)"))
    }

    /// Обход в ширину. Возвращает true, если результат неполный.
    static func search(host: String, root: String, query: String, filter: FileFilter, cancel: CancelFlag,
                       progress: ([FileNode], Int) -> Void) throws -> Bool {
        var f = FtpClient(host: host)
        try f.connect()
        defer { f.close() }
        var queue: [(path: String, depth: Int)] = [(root, 0)]
        var index = 0
        var found: [FileNode] = []
        var partial = false
        while index < queue.count {
            if cancel.isSet { return true }
            if index >= 1500 || found.count >= 500 { return true }
            let dir = queue[index]
            index += 1
            let entries: [FtpClient.Entry]
            do { entries = try f.listEntries(dir.path) }
            catch {
                if index == 1 { throw error }
                partial = true
                // После сбоя канал может рассинхронизироваться — переподключаемся.
                f.close()
                f = FtpClient(host: host)
                try f.connect()
                continue
            }
            for e in entries {
                let path = joinPath(dir.path, e.name)
                let node = FileNode(name: e.name, path: path, directory: e.directory, link: e.link,
                                    size: e.size, dateLabel: e.dateLabel)
                if filter.matches(node) && (query.isEmpty || e.name.localizedCaseInsensitiveContains(query)) {
                    found.append(node)
                }
                if e.directory && !e.link && !["/dev", "/proc", "/mnt/sandbox"].contains(path.lowercased()) {
                    if dir.depth < 6 { queue.append((path, dir.depth + 1)) } else { partial = true }
                }
            }
            progress(found, index)
        }
        return partial
    }

    /// Отправляет папку целиком вместе с вложенными.
    static func uploadFolder(_ f: FtpClient, local: URL, remote: String, status: (String) -> Void) throws {
        let fm = FileManager.default
        guard let walker = fm.enumerator(atPath: local.path) else {
            throw NetError(L("Нет доступа к папке", "No access to the folder"))
        }
        _ = try f.mkdir(remote) // папка может уже существовать
        while let rel = walker.nextObject() as? String {
            let source = local.appendingPathComponent(rel)
            var isDir: ObjCBool = false
            if !fm.fileExists(atPath: source.path, isDirectory: &isDir) { continue }
            let dest = joinPath(remote, rel)
            if isDir.boolValue { _ = try f.mkdir(dest) }
            else if source.lastPathComponent != ".DS_Store" {
                status(rel)
                try f.upload(remotePath: dest, from: source)
            }
        }
    }
}

// MARK: - Модель

@MainActor
final class FilesModel: ObservableObject {
    @Published var path = "/"
    @Published var nodes: [FileNode] = []
    @Published var loading = false
    @Published var error = ""
    @Published var busy = ""
    @Published var progress = 0.0
    @Published var shareItem: ShareItem?
    @Published var document: TextDocument?
    @Published var preview: ImagePreview?
    /// nil — обычный просмотр папки, иначе результаты поиска по вложенным папкам.
    @Published var results: [FileNode]?
    @Published var searching = false
    @Published var searchStatus = ""
    var ip = ""
    private var cancelFlag: CancelFlag?

    func load() async {
        if ip.isEmpty { error = L("Сначала подключитесь к PS4", "Connect to your PS4 first"); return }
        loading = true
        error = ""
        let p = path, target = ip
        do {
            let list = try await runBlocking { try ConsoleService.listDirectory(ip: target, path: p) }
            if p == path { nodes = list }
        } catch {
            if p == path { self.error = shortError(error); nodes = [] }
        }
        loading = false
    }

    func go(_ p: String) async {
        stopSearch()
        results = nil
        path = p
        nodes = []
        await load()
    }
    func up() async { await go(parentPath(path)) }

    private func withFtp<T>(_ work: @escaping (FtpClient) throws -> T) async throws -> T {
        let target = ip
        return try await runBlocking {
            let f = FtpClient(host: target)
            try f.connect()
            defer { f.close() }
            return try work(f)
        }
    }

    /// Выполняет операцию с индикатором; возвращает текст ошибки или nil.
    private func perform(_ title: String, _ work: @escaping (FtpClient) throws -> Void) async -> String? {
        if !busy.isEmpty { return L("Дождитесь окончания операции", "Wait for the current operation to finish") }
        busy = title
        progress = 0
        defer { busy = "" }
        do { try await withFtp(work); return nil }
        catch { return shortError(error) }
    }

    func delete(_ n: FileNode) async -> String? {
        if isBlockedDelete(n.path) { return L("Эта папка защищена", "This folder is protected") }
        let e = await perform(L("Удаляю \(n.name)…", "Deleting \(n.name)…")) { f in
            if n.directory && !n.link {
                if allowsRecursiveDelete(n.path) { try FtpFileOps.removeTree(f, path: n.path) }
                else { try FtpFileOps.check(try f.removeDir(n.path), L("Консоль отклонила удаление", "The console rejected the deletion")) }
            } else {
                try FtpFileOps.check(try f.deleteFile(n.path), L("Консоль отклонила удаление", "The console rejected the deletion"))
            }
        }
        if e == nil { results?.removeAll { $0.path == n.path || $0.path.hasPrefix(n.path + "/") } }
        await load()
        return e
    }

    func rename(_ n: FileNode, to name: String) async -> String? {
        if !isValidName(name) { return L("Недопустимое имя", "Invalid name") }
        if isBlockedDelete(n.path) { return L("Эта папка защищена", "This folder is protected") }
        if name == n.name { return nil }
        let dest = joinPath(parentPath(n.path), name)
        let e = await perform(L("Переименовываю…", "Renaming…")) { f in
            try FtpFileOps.check(try f.rename(from: n.path, to: dest), L("Консоль отклонила переименование", "The console rejected the rename"))
        }
        if e == nil, var list = results {
            list.removeAll { $0.path.hasPrefix(n.path + "/") }
            if let i = list.firstIndex(where: { $0.path == n.path }) { list[i].name = name; list[i].path = dest }
            results = list
        }
        await load()
        return e
    }

    func mkdir(_ name: String) async -> String? {
        if !isValidName(name) { return L("Недопустимое имя", "Invalid name") }
        let dest = joinPath(path, name)
        let e = await perform(L("Создаю папку…", "Creating folder…")) { f in
            try FtpFileOps.check(try f.mkdir(dest), L("Консоль отклонила создание папки", "The console rejected creating the folder"))
        }
        await load()
        return e
    }

    func createFile(_ name: String) async -> String? {
        if !isValidName(name) { return L("Недопустимое имя", "Invalid name") }
        if nodes.contains(where: { $0.name == name }) { return L("Такое имя уже есть", "This name already exists") }
        let dest = joinPath(path, name)
        let e = await perform(L("Создаю файл…", "Creating file…")) { f in
            try f.upload(remotePath: dest, data: Data())
        }
        await load()
        if e == nil, let n = nodes.first(where: { $0.name == name }) { return await edit(n) }
        return e
    }

    func edit(_ n: FileNode) async -> String? {
        if n.size > Int64(TextDocument.maxBytes) {
            return L("Редактор открывает файлы до 1 МБ", "The editor opens files up to 1 MB")
        }
        busy = L("Открываю \(n.name)…", "Opening \(n.name)…")
        progress = 0
        defer { busy = "" }
        do {
            let data = try await withFtp { try $0.download(n.path, maxBytes: TextDocument.maxBytes) }
            document = try TextDocument(node: n, data: data)
            return nil
        } catch { return shortError(error) }
    }

    func save(_ doc: TextDocument, text: String) async -> String? {
        do {
            let data = try doc.encode(text)
            let path = doc.node.path
            try await withFtp { try FtpFileOps.safeWrite($0, path: path, data: data) }
            await load()
            return nil
        } catch { return shortError(error) }
    }

    /// Скачивание: для «Поделиться» или для просмотра фото.
    func download(_ n: FileNode, asPreview: Bool = false) async -> String? {
        if !busy.isEmpty { return L("Дождитесь окончания операции", "Wait for the current operation to finish") }
        busy = L("Скачиваю \(n.name)…", "Downloading \(n.name)…")
        progress = 0
        defer { busy = "" }
        let dest = Paths.dir(Paths.caches, "downloads").appendingPathComponent(n.name)
        do {
            try await withFtp { [weak self] f in
                _ = try f.downloadToFile(n.path, dest: dest, progress: { r, t in
                    if t > 0 { Task { @MainActor in self?.progress = Double(r) / Double(t) } }
                })
            }
            if asPreview { preview = ImagePreview(name: n.name, url: dest) }
            else { shareItem = ShareItem(items: [dest]) }
            return nil
        } catch { return shortError(error) }
    }

    func upload(_ urls: [URL], to dir: String) async -> String? {
        for url in urls {
            let name = url.lastPathComponent
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var isDir: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            let folder = isDir.boolValue
            let e = await perform(L("Отправляю \(name)…", "Uploading \(name)…")) { [weak self] f in
                let remote = joinPath(dir, name)
                if folder {
                    try FtpFileOps.uploadFolder(f, local: url, remote: remote, status: { rel in
                        Task { @MainActor in
                            if self?.busy.isEmpty == false { self?.busy = L("Отправляю \(rel)…", "Uploading \(rel)…") }
                        }
                    })
                } else {
                    try f.upload(remotePath: remote, from: url, progress: { s, t in
                        if t > 0 { Task { @MainActor in self?.progress = Double(s) / Double(t) } }
                    })
                }
            }
            if let e { await load(); return e }
        }
        await load()
        return nil
    }

    func search(_ query: String, filter: FileFilter) async -> String? {
        stopSearch()
        let flag = CancelFlag()
        cancelFlag = flag
        let target = ip, root = path
        results = []
        searching = true
        searchStatus = L("Ищу…", "Searching…")
        do {
            let partial = try await runBlocking { [weak self] () -> Bool in
                try FtpFileOps.search(host: target, root: root, query: query, filter: filter, cancel: flag,
                                      progress: { found, dirs in
                    Task { @MainActor in
                        guard let self, self.cancelFlag === flag, self.searching else { return }
                        self.results = found
                        self.searchStatus = L("Найдено: \(found.count) · проверено папок: \(dirs)", "Found: \(found.count) · folders checked: \(dirs)")
                    }
                })
            }
            guard cancelFlag === flag else { return nil }
            searching = false
            searchStatus = partial
                ? L("Результат неполный: лимит, остановка или недоступные папки", "Incomplete: limit, stop or unreadable folders")
                : L("Поиск завершён", "Search finished")
            return nil
        } catch {
            guard cancelFlag === flag else { return nil }
            searching = false
            results = nil
            return shortError(error)
        }
    }

    /// Останавливает обход; уже найденное остаётся на экране.
    func stopSearch() {
        cancelFlag?.set()
        if searching { searchStatus = L("Поиск остановлен", "Search stopped") }
        searching = false
    }

    func clearSearch() {
        stopSearch()
        cancelFlag = nil
        results = nil
    }
}

// MARK: - Экран

@MainActor
struct FilesView: View {
    @EnvironmentObject var app: AppModel
    @StateObject private var fm = FilesModel()
    @State private var query = ""
    @State private var filter = FileFilter.all
    @State private var deleting: FileNode?
    @State private var renaming: FileNode?
    @State private var renameText = ""
    @State private var newFolder = false
    @State private var newFile = false
    @State private var newName = ""
    @State private var pendingUpload: PendingUpload?
    @State private var dropTargeted = false

    private struct PendingUpload {
        let urls: [URL]
        let dir: String
    }

    private var visible: [FileNode] {
        if let r = fm.results { return r }
        return fm.nodes.filter { filter.matches($0) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
    }

    var body: some View {
        withDrop(withSheets(withDialogs(withAlerts(list))))
    }

    /// Свой приёмник перекрывает общий из RootView: на этом экране всё идёт в открытую папку.
    private func withDrop<V: View>(_ content: V) -> some View {
        content
            .onDrop(of: [.item, .folder], isTargeted: $dropTargeted) { providers in
                receiveDrop(providers)
                return true
            }
            .overlay {
                if dropTargeted {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16)
                            .fill(app.theme.bg.opacity(0.85))
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(app.theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8]))
                        Label(L("Отпустите, чтобы загрузить в \(fm.path)", "Drop to upload to \(fm.path)"), systemImage: "square.and.arrow.down")
                            .foregroundColor(app.theme.text)
                            .padding()
                    }
                    .padding(8)
                    .allowsHitTesting(false)
                }
            }
    }

    private func receiveDrop(_ providers: [NSItemProvider]) {
        if fm.ip.isEmpty { app.showToast(L("Сначала подключитесь к PS4", "Connect to your PS4 first")); return }
        if !fm.busy.isEmpty { app.showToast(L("Дождитесь окончания операции", "Wait for the current operation to finish")); return }
        // Папку назначения запоминаем сразу: пока копируются файлы, пользователь может уйти дальше.
        let dir = fm.path
        DropLoader.load(providers) { urls, failed in
            if failed > 0 { app.showToast(L("Не удалось прочитать объектов: \(failed)", "Could not read items: \(failed)")) }
            if !urls.isEmpty { queueUpload(urls, to: dir) }
        }
    }

    private var list: some View {
        List {
            Section {
                Text(fm.path).font(.footnote.monospaced()).foregroundColor(app.theme.accent)
                if fm.path != "/" {
                    Button { query = ""; Task { await fm.up() } } label: { Label(L("Наверх", "Up"), systemImage: "arrow.up.left") }
                }
                Picker("", selection: $filter) {
                    ForEach(FileFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if fm.searching {
                    Button { fm.stopSearch() } label: { Label(L("Остановить поиск", "Stop search"), systemImage: "stop.circle") }
                } else if !query.isEmpty || filter != .all {
                    Button { startSearch() } label: { Label(L("Искать во вложенных папках", "Search subfolders"), systemImage: "magnifyingglass") }
                }
                if fm.results != nil {
                    Text(fm.searchStatus).font(.caption).foregroundColor(app.theme.muted)
                }
            }
            if !fm.busy.isEmpty {
                Section { ProgressView(value: fm.progress) { Text(fm.busy) } }
            }
            if !fm.error.isEmpty {
                Section { Text(fm.error).foregroundColor(app.theme.bad) }
            }
            Section {
                if fm.loading && fm.nodes.isEmpty { ProgressView() }
                ForEach(visible) { row($0) }
                if visible.isEmpty && !fm.loading && !fm.searching {
                    Text(L("Ничего нет", "Nothing here")).foregroundColor(app.theme.muted)
                }
            }
        }
        .listRowBackground(app.theme.card)
        .scrollContentBackground(.hidden)
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Файлы PS4", "PS4 Files"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L("Имя файла или папки", "File or folder name"))
        .onSubmit(of: .search) { startSearch() }
        .onChange(of: query) { _ in fm.clearSearch() }
        .onChange(of: filter) { _ in fm.clearSearch() }
        .refreshable { fm.clearSearch(); await fm.load() }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) { addMenu }
        }
        .task { fm.ip = app.ip; if fm.nodes.isEmpty { await fm.load() } }
        .onDisappear { fm.stopSearch() }
    }

    private var addMenu: some View {
        Menu {
            Button { newName = ""; newFile = true } label: { Label(L("Новый файл", "New file"), systemImage: "doc.badge.plus") }
            Button { newName = ""; newFolder = true } label: { Label(L("Новая папка", "New folder"), systemImage: "folder.badge.plus") }
            Divider()
            Button {
                let dir = fm.path
                FilePicker.present(multiple: true) { queueUpload($0, to: dir) }
            } label: { Label(L("Загрузить файлы", "Upload files"), systemImage: "square.and.arrow.up") }
            Button {
                let dir = fm.path
                MediaPicker.present { queueUpload($0, to: dir) }
            } label: { Label(L("Загрузить из Фото", "Upload from Photos"), systemImage: "photo.on.rectangle") }
            Button {
                let dir = fm.path
                FolderPicker.present { queueUpload([$0], to: dir) }
            } label: { Label(L("Загрузить папку", "Upload a folder"), systemImage: "folder.badge.gearshape") }
        } label: { Image(systemName: "plus") }
        .disabled(!fm.busy.isEmpty)
    }

    private func row(_ n: FileNode) -> some View {
        let isFolder = n.directory || n.link
        let details = [n.size >= 0 && !n.directory ? formatBytes(n.size) : "", n.dateLabel]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return Button { open(n) } label: {
            HStack {
                Image(systemName: isFolder ? "folder.fill" : (isImageName(n.name) ? "photo.fill" : "doc.fill"))
                    .foregroundColor(isFolder ? app.theme.accent : app.theme.muted)
                VStack(alignment: .leading) {
                    Text(n.name).foregroundColor(app.theme.text)
                    Text(details).font(.caption).foregroundColor(app.theme.muted)
                    if fm.results != nil {
                        Text(parentPath(n.path)).font(.caption2.monospaced()).foregroundColor(app.theme.muted)
                    }
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { deleting = n } label: { Label(L("Удалить", "Delete"), systemImage: "trash") }
            Button { renameText = n.name; renaming = n } label: { Label(L("Имя", "Rename"), systemImage: "pencil") }.tint(.orange)
        }
        .contextMenu {
            if !isFolder {
                Button { run { await fm.edit(n) } } label: { Label(L("Редактировать как текст", "Edit as text"), systemImage: "square.and.pencil") }
                Button { run { await fm.download(n) } } label: { Label(L("Скачать / поделиться", "Download / share"), systemImage: "square.and.arrow.down") }
            }
            if fm.results != nil {
                Button { query = ""; Task { await fm.go(parentPath(n.path)) } } label: { Label(L("Открыть расположение", "Show location"), systemImage: "folder") }
            }
            Button { UIPasteboard.general.string = n.path } label: { Label(L("Копировать путь", "Copy path"), systemImage: "doc.on.doc") }
            Button { renameText = n.name; renaming = n } label: { Label(L("Переименовать", "Rename"), systemImage: "pencil") }
            Button(role: .destructive) { deleting = n } label: { Label(L("Удалить", "Delete"), systemImage: "trash") }
        }
    }

    private func open(_ n: FileNode) {
        if n.directory || n.link { query = ""; Task { await fm.go(n.path) } }
        else if isImageName(n.name) { run { await fm.download(n, asPreview: true) } }
        else if isTextName(n.name) && n.size <= Int64(TextDocument.maxBytes) { run { await fm.edit(n) } }
        else { run { await fm.download(n) } }
    }

    private func run(_ work: @escaping @MainActor () async -> String?) {
        Task { if let e = await work() { app.showToast(e) } }
    }

    private func startSearch() {
        let q = query, f = filter
        run { await fm.search(q, filter: f) }
    }

    private func queueUpload(_ urls: [URL], to dir: String) {
        let upload = PendingUpload(urls: urls, dir: dir)
        run {
            var existing = Set(fm.nodes.map(\.name))
            if dir != fm.path {
                let ip = fm.ip
                do { existing = Set(try await runBlocking { try ConsoleService.listDirectory(ip: ip, path: dir) }.map(\.name)) }
                catch {
                    upload.urls.forEach(removeTemporaryCopy)
                    return shortError(error)
                }
            }
            if urls.contains(where: { existing.contains($0.lastPathComponent) }) { pendingUpload = upload }
            else { startUpload(upload) }
            return nil
        }
    }

    private func startUpload(_ u: PendingUpload) {
        run {
            let e = await fm.upload(u.urls, to: u.dir)
            u.urls.forEach(removeTemporaryCopy)
            return e
        }
    }

    private func withAlerts<V: View>(_ content: V) -> some View {
        content
            .alert(L("Новая папка", "New folder"), isPresented: $newFolder) {
                TextField(L("Имя", "Name"), text: $newName)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(L("Создать", "Create")) { let name = newName; run { await fm.mkdir(name) } }
                Button(L("Отмена", "Cancel"), role: .cancel) {}
            }
            .alert(L("Новый файл", "New file"), isPresented: $newFile) {
                TextField("config.ini", text: $newName)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(L("Создать", "Create")) { let name = newName; run { await fm.createFile(name) } }
                Button(L("Отмена", "Cancel"), role: .cancel) {}
            }
            .alert(L("Переименовать", "Rename"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField(L("Имя", "Name"), text: $renameText)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(L("Переименовать", "Rename")) {
                    if let n = renaming { let name = renameText; run { await fm.rename(n, to: name) } }
                    renaming = nil
                }
                Button(L("Отмена", "Cancel"), role: .cancel) { renaming = nil }
            } message: {
                Text(isCriticalPath(renaming?.path ?? "/data") ? L("⚠️ Системная область: переименование может сломать консоль.", "⚠️ System area: renaming may break the console.") : "")
            }
    }

    private func withDialogs<V: View>(_ content: V) -> some View {
        content
            .confirmationDialog(L("Удалить?", "Delete?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                if let n = deleting, !isBlockedDelete(n.path) {
                    Button(L("Удалить «\(n.name)»", "Delete “\(n.name)”"), role: .destructive) {
                        run { await fm.delete(n) }
                        deleting = nil
                    }
                }
                Button(L("Отмена", "Cancel"), role: .cancel) { deleting = nil }
            } message: { Text(deleteMessage) }
            .background(
                Color.clear.confirmationDialog(L("Заменить существующие?", "Replace existing?"),
                                               isPresented: Binding(get: { pendingUpload != nil }, set: { if !$0 { pendingUpload = nil } }),
                                               titleVisibility: .visible) {
                    Button(L("Заменить", "Replace"), role: .destructive) {
                        if let u = pendingUpload { startUpload(u) }
                        pendingUpload = nil
                    }
                    Button(L("Отмена", "Cancel"), role: .cancel) {
                        pendingUpload?.urls.forEach(removeTemporaryCopy)
                        pendingUpload = nil
                    }
                } message: {
                    Text(L("Файлы с такими именами будут перезаписаны.", "Files with the same names will be overwritten."))
                }
            )
    }

    private func withSheets<V: View>(_ content: V) -> some View {
        content
            .sheet(item: $fm.shareItem) { ShareSheet(items: $0.items) }
            .sheet(item: $fm.document) { doc in
                TextEditorSheet(doc: doc) { await fm.save(doc, text: $0) }
            }
            .sheet(item: $fm.preview) { ImagePreviewSheet(item: $0) }
    }

    private var deleteMessage: String {
        guard let n = deleting else { return "" }
        if isBlockedDelete(n.path) { return L("Эта папка защищена, удаление заблокировано.", "This folder is protected, deletion is blocked.") }
        if isCriticalPath(n.path) && !allowsRecursiveDelete(n.path) {
            return L("⚠️ Это системная область. Удаление может сломать консоль! Папки удаляются только пустыми.", "⚠️ This is a system area. Deleting may break the console! Folders can only be deleted when empty.")
        }
        if n.directory && !n.link {
            return allowsRecursiveDelete(n.path)
                ? L("Папка «\(n.name)» и ВСЁ её содержимое будут удалены без возможности восстановления.", "Folder “\(n.name)” and EVERYTHING in it will be permanently deleted.")
                : L("Здесь папку можно удалить только пустой.", "Here a folder can only be deleted when empty.")
        }
        return L("«\(n.name)» будет удалён с консоли без возможности восстановления.", "“\(n.name)” will be permanently deleted from the console.")
    }
}

// MARK: - Редактор и просмотр

@MainActor
private struct TextEditorSheet: View {
    let doc: TextDocument
    let save: (String) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var saved: String
    @State private var saving = false
    @State private var error = ""
    @State private var confirmClose = false

    init(doc: TextDocument, save: @escaping (String) async -> String?) {
        self.doc = doc
        self.save = save
        _text = State(initialValue: doc.text)
        _saved = State(initialValue: doc.text)
    }

    private var dirty: Bool { text != saved }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !error.isEmpty { Text(error).font(.footnote).foregroundColor(.red).padding(8) }
                CodeTextView(text: $text)
            }
            .navigationTitle(doc.node.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Закрыть", "Close")) { if dirty { confirmClose = true } else { dismiss() } }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() }
                    else { Button(L("Сохранить", "Save")) { commit() }.disabled(!dirty) }
                }
            }
            .confirmationDialog(L("Изменения не сохранены", "Unsaved changes"), isPresented: $confirmClose, titleVisibility: .visible) {
                Button(L("Не сохранять", "Discard"), role: .destructive) { dismiss() }
                Button(L("Отмена", "Cancel"), role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(dirty || saving)
    }

    private func commit() {
        saving = true
        error = ""
        let current = text
        Task {
            if let e = await save(current) { error = e } else { saved = current }
            saving = false
        }
    }
}

/// UITextView без «умных» кавычек и автозамены: они ломают JSON, XML и ini.
private struct CodeTextView: UIViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        v.autocorrectionType = .no
        v.autocapitalizationType = .none
        v.spellCheckingType = .no
        v.smartQuotesType = .no
        v.smartDashesType = .no
        v.smartInsertDeleteType = .no
        v.keyboardDismissMode = .interactive
        v.delegate = context.coordinator
        v.text = text
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CodeTextView
        init(_ parent: CodeTextView) { self.parent = parent }
        func textViewDidChange(_ v: UITextView) { parent.text = v.text }
    }
}

private struct ImagePreviewSheet: View {
    let item: ImagePreview
    @Environment(\.dismiss) private var dismiss
    @State private var sharing = false

    var body: some View {
        NavigationStack {
            Group {
                if let img = UIImage(contentsOfFile: item.url.path) {
                    Image(uiImage: img).resizable().scaledToFit()
                } else {
                    Text(L("Не удалось показать изображение", "Could not display the image"))
                }
            }
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Закрыть", "Close")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button { sharing = true } label: { Image(systemName: "square.and.arrow.up") }
                }
            }
            .sheet(isPresented: $sharing) { ShareSheet(items: [item.url]) }
        }
    }
}

// MARK: - Выбор фото и папок

@MainActor
private func topController() -> UIViewController? {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }
    var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
    while let next = top?.presentedViewController { top = next }
    return top
}

@MainActor
private final class FolderPicker: NSObject, UIDocumentPickerDelegate {
    private static var active: FolderPicker?
    private let onPick: @MainActor (URL) -> Void
    private init(_ onPick: @escaping @MainActor (URL) -> Void) { self.onPick = onPick }

    static func present(_ onPick: @escaping @MainActor (URL) -> Void) {
        let delegate = FolderPicker(onPick)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = delegate
        active = delegate
        topController()?.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let u = urls.first { onPick(u) }
        Self.active = nil
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { Self.active = nil }
}

@MainActor
private final class MediaPicker: NSObject, PHPickerViewControllerDelegate {
    private static var active: MediaPicker?
    private let onPick: @MainActor ([URL]) -> Void
    private init(_ onPick: @escaping @MainActor ([URL]) -> Void) { self.onPick = onPick }

    static func present(_ onPick: @escaping @MainActor ([URL]) -> Void) {
        var config = PHPickerConfiguration()
        config.selectionLimit = 0
        config.preferredAssetRepresentationMode = .compatible
        let delegate = MediaPicker(onPick)
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = delegate
        active = delegate
        topController()?.present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        let providers = results.map(\.itemProvider)
        Task {
            var urls: [URL] = []
            for p in providers {
                if let u = await Self.copy(p) { urls.append(u) }
            }
            if !urls.isEmpty { onPick(urls) }
            Self.active = nil
        }
    }

    nonisolated private static func copy(_ provider: NSItemProvider) async -> URL? {
        let types = provider.registeredTypeIdentifiers
        guard let type = types.contains(UTType.jpeg.identifier) ? UTType.jpeg.identifier : types.first else { return nil }
        let suggested = provider.suggestedName
        return await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { source, _ in
                guard let source else { cont.resume(returning: nil); return }
                let base = suggested.map { ($0 as NSString).deletingPathExtension }
                    ?? source.deletingPathExtension().lastPathComponent
                let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
                let dest = dir.appendingPathComponent(base + "." + source.pathExtension.lowercased())
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: source, to: dest)
                    cont.resume(returning: dest)
                } catch { cont.resume(returning: nil) }
            }
        }
    }
}

// MARK: - Перетаскивание

private enum DropLoader {
    /// Загрузку каждого объекта нужно начать прямо в обработчике drop,
    /// а скопировать — до выхода из замыкания, пока временный файл существует.
    static func load(_ providers: [NSItemProvider], done: @escaping @MainActor ([URL], Int) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        var failed = 0
        for provider in providers {
            let types = provider.registeredTypeIdentifiers
            let folderType = types.first { UTType($0)?.conforms(to: .directory) == true }
            guard let type = folderType ?? types.first else { failed += 1; continue }
            let suggested = provider.suggestedName
            group.enter()
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { source, _ in
                let copy = source.flatMap { copyToTemporary($0, suggested: suggested) }
                lock.lock()
                if let copy { urls.append(copy) } else { failed += 1 }
                lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let result = urls, errors = failed
            Task { @MainActor in done(result, errors) }
        }
    }

    private static func copyToTemporary(_ source: URL, suggested: String?) -> URL? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        _ = fm.fileExists(atPath: source.path, isDirectory: &isDir)
        var name = source.lastPathComponent
        if let s = suggested, !s.isEmpty {
            if isDir.boolValue || !(s as NSString).pathExtension.isEmpty { name = s }
            else if !source.pathExtension.isEmpty { name = s + "." + source.pathExtension }
            else { name = s }
        }
        name = name.replacingOccurrences(of: "/", with: "_")
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let dest = dir.appendingPathComponent(name)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: dest)
            return dest
        } catch { return nil }
    }
}
