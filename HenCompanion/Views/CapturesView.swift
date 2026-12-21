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
                Picker(L("Тип", "Type"), selection: $filter) {
                    Text(L("Все", "All")).tag(0); Text(L("Фото", "Photos")).tag(1); Text(L("Видео", "Videos")).tag(2)
                }.pickerStyle(.segmented)
                if app.capturesLoading { ProgressView(app.captureStatus) }
                else if !app.captureStatus.isEmpty {
                    Text(app.captureStatus).font(.caption).foregroundColor(app.theme.muted)
                }
                if list.isEmpty && !app.capturesLoading {
                    NotConnectedView(text: app.connected ? L("Потяните вниз, чтобы найти захваты.", "Pull down to find captures.") : L("Подключитесь к PS4, чтобы увидеть захваты.", "Connect to your PS4 to see captures."))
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
        .navigationTitle(L("Захваты", "Captures"))
        .refreshable { await app.scanCaptures() }
        .task { if app.captures.isEmpty && app.connected { await app.scanCaptures() } }
        .fullScreenCover(item: $selected) { c in CaptureViewer(captures: list, start: c) }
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
        guard url == nil else { return }
        error = ""
        var size = capture.size
        if size <= 0 {
            size = (try? await runBlocking {
                let f = FtpClient(host: ip)
                try f.connect()
                defer { f.close() }
                return f.size(capture.remotePath)
            }) ?? -1
        }
        if Task.isCancelled { return } // уже перелистнули дальше
        if size <= 0 { error = L("Не удалось узнать размер видео", "Could not get the video size"); return }
        let p = VideoProxy(ip: ip, remotePath: capture.remotePath, size: size)
        do {
            try p.start()
            proxy = p
            url = p.url
        } catch { self.error = shortError(error) }
    }

    func stop() { proxy?.stop(); proxy = nil; url = nil }
}

@MainActor
final class CaptureLoader: ObservableObject {
    @Published var progress = 0.0
    @Published var url: URL?
    @Published var error = ""
    private var cancel = Box<Bool>(false)
    private var loading = false

    func load(ip: String, capture: Capture) async {
        guard url == nil, !loading else { return }
        let flag = Box<Bool>(false) // новый флаг на каждую попытку
        cancel = flag
        loading = true
        error = ""
        progress = 0
        do {
            let u = try await runBlocking {
                try ConsoleService.downloadCapture(ip: ip, capture: capture, progress: { [weak self] r, t in
                    if t > 0 { Task { @MainActor in self?.progress = Double(r) / Double(t) } }
                }, isCancelled: { flag.withLock { $0 } })
            }
            if flag === cancel { url = u }
        } catch {
            if flag === cancel { self.error = shortError(error) }
        }
        if flag === cancel { loading = false }
    }

    func stop() {
        cancel.withLock { $0 = true }
        cancel = Box<Bool>(false)
        loading = false
    }
}

/// Полноэкранный просмотр: свайп влево/вправо листает фото и видео.
struct CaptureViewer: View {
    @Environment(\.dismiss) private var dismiss
    let captures: [Capture]
    @State private var current: String

    init(captures: [Capture], start: Capture) {
        self.captures = captures
        _current = State(initialValue: start.id)
    }

    private var position: Int { (captures.firstIndex { $0.id == current } ?? 0) + 1 }

    var body: some View {
        VStack(spacing: 0) {
            // Верхняя строка стоит над плеером и не перекрывает его кнопки.
            ZStack {
                Text(L("\(position) из \(captures.count)", "\(position) of \(captures.count)"))
                    .font(.subheadline.weight(.semibold)).foregroundColor(.white.opacity(0.8))
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill").font(.title).foregroundColor(.white)
                    }
                    .accessibilityLabel(L("Закрыть", "Close"))
                    Spacer()
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            TabView(selection: $current) {
                ForEach(captures) { c in
                    CapturePage(capture: c, active: c.id == current).tag(c.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
        .background(Color.black.ignoresSafeArea())
        .overlay(ToastOverlay())
        .onAppear {
            // Звук играет даже при включённом беззвучном режиме iPhone.
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        .onDisappear {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

/// Одна страница: медиа сверху, название и кнопки под ним.
private struct CapturePage: View {
    @EnvironmentObject var app: AppModel
    let capture: Capture
    let active: Bool
    @StateObject private var loader = CaptureLoader()
    @StateObject private var stream = VideoStreamModel()
    @State private var downloading = false
    @State private var player: AVPlayer?
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 12) {
            media.frame(maxWidth: .infinity, maxHeight: .infinity)

            Text(app.captureTitle(capture))
                .font(.footnote).foregroundColor(.white.opacity(0.8))
                .multilineTextAlignment(.center).lineLimit(2)
                .padding(.horizontal)

            actions.frame(height: 34).padding(.bottom, 8)
        }
        // Грузим и играем только открытую страницу.
        .task(id: active) {
            guard active else { stop(); return }
            if capture.video { await stream.start(ip: app.ip, capture: capture) }
            else { await loader.load(ip: app.ip, capture: capture) }
        }
        .onDisappear { stop(); image = nil }
    }

    @ViewBuilder private var media: some View {
        if capture.video {
            if let su = stream.url {
                VideoPlayer(player: player)
                    .onAppear {
                        guard active else { return }
                        player = AVPlayer(url: su)
                        player?.play()
                    }
            } else if !stream.error.isEmpty {
                Text(stream.error).foregroundColor(.red).padding()
            } else {
                ProgressView().tint(.white)
            }
        } else if let u = loader.url {
            if let img = image {
                ZoomableImage(image: img)
            } else {
                ProgressView().tint(.white).onAppear { image = UIImage(contentsOfFile: u.path) }
            }
        } else if !loader.error.isEmpty {
            Text(loader.error).foregroundColor(.red).padding()
        } else {
            VStack(spacing: 10) {
                ProgressView(value: loader.progress).frame(width: 200)
                Text(L("Загружаю с PS4… \(Int(loader.progress * 100))%", "Loading from PS4… \(Int(loader.progress * 100))%")).foregroundColor(.white)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 32) {
            if let u = loader.url {
                Button { saveToPhotos(u) } label: { Label(L("В Фото", "To Photos"), systemImage: "square.and.arrow.down") }
                ShareLink(item: u) { Label(L("Поделиться", "Share"), systemImage: "square.and.arrow.up") }
            } else if capture.video {
                if downloading && loader.error.isEmpty {
                    ProgressView(value: loader.progress).tint(.white).frame(width: 160)
                } else {
                    Button {
                        downloading = true
                        Task { await loader.load(ip: app.ip, capture: capture) }
                    } label: { Label(L("Скачать", "Download"), systemImage: "arrow.down.circle") }
                }
            }
        }
        .foregroundColor(.white)
    }

    private func stop() {
        player?.pause()
        player = nil
        stream.stop()
        loader.stop()
        downloading = false
    }

    private func saveToPhotos(_ url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in app.showToast(L("Нет доступа к Фото", "No access to Photos")) }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                if capture.video { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }
                else { PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url) }
            }, completionHandler: { ok, _ in
                Task { @MainActor in app.showToast(ok ? L("Сохранено в Фото", "Saved to Photos") : L("Не удалось сохранить", "Could not save")) }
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
