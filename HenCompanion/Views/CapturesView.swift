import SwiftUI
import AVKit
import Photos

struct CapturesView: View {
    @EnvironmentObject var app: AppModel
    @State private var filter = 0 // 0 все, 1 фото, 2 видео
    @State private var selected: Capture?

    private var list: [Capture] {
        app.captures.filter { filter == 0 || (filter == 1 && !$0.video) || (filter == 2 && $0.video) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Picker("Тип", selection: $filter) {
                    Text("Все").tag(0); Text("Фото").tag(1); Text("Видео").tag(2)
                }.pickerStyle(.segmented)
                if app.capturesLoading { ProgressView(app.captureStatus) }
                else if !app.captureStatus.isEmpty {
                    Text(app.captureStatus).font(.caption).foregroundColor(app.theme.muted)
                }
                if list.isEmpty && !app.capturesLoading {
                    NotConnectedView(text: app.connected ? "Потяните вниз, чтобы найти захваты." : "Подключитесь к PS4, чтобы увидеть захваты.")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                    ForEach(list) { c in
                        CaptureCell(capture: c).onTapGesture { selected = c }
                    }
                }
            }
            .padding()
            .hidesTabBarOnScroll()
        }
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Захваты")
        .refreshable { await app.scanCaptures() }
        .task { if app.captures.isEmpty && app.connected { await app.scanCaptures() } }
        .fullScreenCover(item: $selected) { c in CaptureViewer(capture: c) }
    }
}

struct CaptureCell: View {
    @EnvironmentObject var app: AppModel
    let capture: Capture
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            app.theme.card
            if let i = image {
                Image(uiImage: i).resizable().scaledToFill()
            } else {
                Image(systemName: capture.video ? "video.fill" : "photo").foregroundColor(app.theme.muted)
            }
            if capture.video {
                Image(systemName: "play.circle.fill").font(.title2).foregroundColor(.white).padding(6)
            }
        }
        .frame(height: 100)
        .clipped()
        .cornerRadius(10)
        .contentShape(Rectangle())
        .task { if image == nil { image = await app.thumbnail(for: capture) } }
    }
}

@MainActor
final class VideoStreamModel: ObservableObject {
    @Published var url: URL?
    @Published var error = ""
    private var proxy: VideoProxy?

    func start(ip: String, capture: Capture) async {
        var size = capture.size
        if size <= 0 {
            size = (try? await runBlocking {
                let f = FtpClient(host: ip)
                try f.connect()
                defer { f.close() }
                return f.size(capture.remotePath)
            }) ?? -1
        }
        if size <= 0 { error = "Не удалось узнать размер видео"; return }
        let p = VideoProxy(ip: ip, remotePath: capture.remotePath, size: size)
        do {
            try p.start()
            proxy = p
            url = p.url
        } catch { self.error = shortError(error) }
    }

    func stop() { proxy?.stop(); proxy = nil }
}

@MainActor
final class CaptureLoader: ObservableObject {
    @Published var progress = 0.0
    @Published var url: URL?
    @Published var error = ""
    private let cancel = Box<Bool>(false)

    func load(ip: String, capture: Capture) async {
        let flag = cancel
        do {
            let u = try await runBlocking {
                try ConsoleService.downloadCapture(ip: ip, capture: capture, progress: { [weak self] r, t in
                    if t > 0 { Task { @MainActor in self?.progress = Double(r) / Double(t) } }
                }, isCancelled: { flag.withLock { $0 } })
            }
            url = u
        } catch {
            self.error = shortError(error)
        }
    }

    func stop() { cancel.withLock { $0 = true } }
}

struct CaptureViewer: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let capture: Capture
    @StateObject private var loader = CaptureLoader()
    @StateObject private var stream = VideoStreamModel()
    @State private var downloading = false
    @State private var player: AVPlayer?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if capture.video {
                if let su = stream.url {
                    VideoPlayer(player: player)
                        .onAppear { player = AVPlayer(url: su); player?.play() }
                        .onDisappear { player?.pause() }
                } else if !stream.error.isEmpty {
                    Text(stream.error).foregroundColor(.red).padding()
                } else {
                    ProgressView().tint(.white)
                }
            } else if let u = loader.url {
                if let img = image {
                    ZoomableImage(image: img)
                } else {
                    ProgressView().onAppear { image = UIImage(contentsOfFile: u.path) }
                }
            } else if !loader.error.isEmpty {
                Text(loader.error).foregroundColor(.red).padding()
            } else {
                VStack(spacing: 10) {
                    ProgressView(value: loader.progress).frame(width: 200)
                    Text("Загружаю с PS4… \(Int(loader.progress * 100))%").foregroundColor(.white)
                }
            }
            VStack {
                HStack {
                    Button { loader.stop(); stream.stop(); player?.pause(); dismiss() } label: {
                        Image(systemName: "xmark.circle.fill").font(.title).foregroundColor(.white)
                    }
                    Spacer()
                    if capture.video && loader.url == nil {
                        Button {
                            downloading = true
                            Task { await loader.load(ip: app.ip, capture: capture) }
                        } label: {
                            if downloading { ProgressView(value: loader.progress).tint(.white).frame(width: 40) }
                            else { Image(systemName: "arrow.down.circle").font(.title2).foregroundColor(.white) }
                        }
                    }
                    if let u = loader.url {
                        Button { saveToPhotos(u) } label: {
                            Image(systemName: "square.and.arrow.down").font(.title2).foregroundColor(.white)
                        }
                        ShareLink(item: u) { Image(systemName: "square.and.arrow.up").font(.title2).foregroundColor(.white) }
                    }
                }
                .padding()
                Spacer()
                Text(app.captureTitle(capture)).foregroundColor(.white.opacity(0.8)).font(.footnote).padding()
            }
        }
        .task {
            if capture.video { await stream.start(ip: app.ip, capture: capture) }
            else { await loader.load(ip: app.ip, capture: capture) }
        }
        .onDisappear { stream.stop(); player?.pause() }
    }

    private func saveToPhotos(_ url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in app.showToast("Нет доступа к Фото") }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                if capture.video { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }
                else { PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url) }
            }, completionHandler: { ok, _ in
                Task { @MainActor in app.showToast(ok ? "Сохранено в Фото" : "Не удалось сохранить") }
            })
        }
    }
}

struct ZoomableImage: View {
    let image: UIImage
    @State private var scale: CGFloat = 1
    @GestureState private var gesture: CGFloat = 1

    var body: some View {
        Image(uiImage: image).resizable().scaledToFit()
            .scaleEffect(scale * gesture)
            .gesture(MagnificationGesture()
                .updating($gesture) { v, s, _ in s = v }
                .onEnded { scale = max(1, min(6, scale * $0)) })
            .onTapGesture(count: 2) { withAnimation { scale = scale > 1 ? 1 : 2.5 } }
    }
}
