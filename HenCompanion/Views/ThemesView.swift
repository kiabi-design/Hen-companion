import SwiftUI
import UIKit

/// Темы, установленные на PS4: это дополнения (ac.pkg), у которых в param.sfo IRO_TAG = 2.
enum ThemeScanner {
    struct Item: Identifiable {
        let id: String
        let icon: URL
    }

    private static var cacheDir: URL { Paths.dir(Paths.support, "themes") }

    static func cached() -> [Item] {
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "png" }
            .map { Item(id: $0.deletingPathExtension().lastPathComponent, icon: $0) }
            .sorted { $0.id < $1.id }
    }

    static func scan(ip: String) throws -> [Item] {
        let ftp = FtpClient(host: ip)
        try ftp.connect()
        defer { ftp.close() }

        var found: [(id: String, pkg: String)] = []
        var listed = false
        for root in ["/user/addcont", "/mnt/ext0/user/addcont"] {
            guard let titles = try? ftp.listEntries(root) else { continue }
            listed = true
            for t in titles where t.directory || t.link {
                guard let labels = try? ftp.listEntries(root + "/" + t.name) else { continue }
                for l in labels where l.directory || l.link {
                    found.append(("\(t.name)_\(l.name)", "\(root)/\(t.name)/\(l.name)/ac.pkg"))
                }
            }
        }
        if !listed { throw NetError("Не удалось открыть /user/addcont") }

        var keep = Set<String>()
        for f in found {
            let dest = cacheDir.appendingPathComponent("\(f.id).png")
            if FileManager.default.fileExists(atPath: dest.path) {
                keep.insert(f.id)
            } else if let data = themeIcon(ip: ip, pkg: f.pkg) {
                try? data.write(to: dest)
                keep.insert(f.id)
            }
        }
        // Удалённые с консоли темы убираем и из кэша.
        for item in cached() where !keep.contains(item.id) {
            try? FileManager.default.removeItem(at: item.icon)
        }
        return cached()
    }

    /// Читает только нужные куски PKG. Возвращает icon0.png, если это тема.
    private static func themeIcon(ip: String, pkg: String) -> Data? {
        guard let head = read(ip, pkg, 0, 32), be32(head, 0) == 0x7F434E54 else { return nil }
        let count = be32(head, 0x10)
        let tableOffset = be32(head, 0x18)
        guard count > 0, count < 1000, let table = read(ip, pkg, tableOffset, count * 32) else { return nil }

        var entries: [Int: (offset: Int, size: Int)] = [:]
        for i in 0..<count {
            let e = i * 32
            entries[be32(table, e)] = (be32(table, e + 16), be32(table, e + 20))
        }
        guard let sfo = entries[0x1000], sfo.size > 0, sfo.size < 65_536,
              let sfoData = read(ip, pkg, sfo.offset, sfo.size),
              SfoParser.parse(sfoData)["IRO_TAG"] == "2",
              let icon = entries[0x1200], icon.size > 0, icon.size < 4_194_304,
              let png = read(ip, pkg, icon.offset, icon.size),
              UIImage(data: png) != nil else { return nil }
        return png
    }

    private static func be32(_ d: Data, _ o: Int) -> Int {
        let b = [UInt8](d.dropFirst(o).prefix(4))
        return b.count == 4 ? b.reduce(0) { ($0 << 8) | Int($1) } : 0
    }

    /// Отдельное соединение на каждый кусок: передачу мы обрываем на середине.
    private static func read(_ ip: String, _ path: String, _ offset: Int, _ length: Int) -> Data? {
        let ftp = FtpClient(host: ip)
        do {
            try ftp.connect()
            defer { ftp.close() }
            let sock = try ftp.openRange(path, offset: Int64(offset))
            defer { sock.close() }
            var out = Data()
            while out.count < length {
                let chunk = try sock.readSome(max: min(16384, length - out.count))
                if chunk.isEmpty { break }
                out.append(chunk)
            }
            return out.count >= length ? Data(out.prefix(length)) : nil
        } catch {
            return nil
        }
    }
}

struct ThemesView: View {
    @EnvironmentObject var app: AppModel
    @State private var items: [ThemeScanner.Item] = []
    @State private var loading = false

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 14)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(items) { tile($0) }
            }
            .padding()
            .hidesTabBarOnScroll()
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: app.connected) { await load() }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                NavigationLink { ThemeDiagView() } label: { Image(systemName: "magnifyingglass") }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                if loading {
                    ProgressView()
                } else {
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                }
            }
        }
    }

    private func tile(_ item: ThemeScanner.Item) -> some View {
        Button {
            app.showToast("Пока выберите тему на PS4: Настройки → Темы")
        } label: {
            ZStack {
                app.theme.card
                if let img = UIImage(contentsOfFile: item.icon.path) {
                    Image(uiImage: img).resizable().scaledToFill()
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        items = ThemeScanner.cached()
        let ip = app.ip
        guard app.connected, !ip.isEmpty, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            items = try await Task.detached { try ThemeScanner.scan(ip: ip) }.value
        } catch {
            app.showToast(shortError(error))
        }
    }
}
