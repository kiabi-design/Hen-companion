import SwiftUI
import UIKit
import ImageIO

struct Card<Content: View>: View {
    @EnvironmentObject var app: AppModel
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(app.theme.card)
            .cornerRadius(16)
    }
}

struct SectionTitle: View {
    @EnvironmentObject var app: AppModel
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundColor(app.theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
    }
}

struct PrimaryButton: View {
    @EnvironmentObject var app: AppModel
    let title: String
    var icon: String? = nil
    var destructive = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let i = icon { Image(systemName: i) }
                Text(title).fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(destructive ? app.theme.bad : app.theme.accent)
            .foregroundColor(.white)
            .cornerRadius(12)
        }
    }
}

struct SecondaryButton: View {
    @EnvironmentObject var app: AppModel
    let title: String
    var icon: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let i = icon { Image(systemName: i) }
                Text(title).fontWeight(.medium)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(app.theme.bg.opacity(0.6))
            .foregroundColor(app.theme.accent)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(app.theme.accent.opacity(0.6), lineWidth: 1))
            .cornerRadius(12)
        }
    }
}

struct StatusDot: View {
    let color: Color
    var body: some View {
        Circle().fill(color).frame(width: 10, height: 10)
    }
}

struct KeyValueRow: View {
    @EnvironmentObject var app: AppModel
    let key: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).foregroundColor(app.theme.muted)
            Spacer(minLength: 12)
            Text(value).foregroundColor(app.theme.text).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}

enum CoverCache {
    static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()
    private static var missing = Set<String>()

    static func image(_ id: String) -> UIImage? {
        let key = id as NSString
        if let i = cache.object(forKey: key) { return i }
        if missing.contains(id) { return nil }
        // Декодируем сразу уменьшенную копию: меньше памяти и нагрузки при прокрутке.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 512
        ]
        guard let src = CGImageSourceCreateWithURL(ConsoleService.coverURL(id) as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            missing.insert(id)
            return nil
        }
        let img = UIImage(cgImage: cg)
        cache.setObject(img, forKey: key, cost: cg.bytesPerRow * cg.height)
        return img
    }
    static func forgetMisses() { missing.removeAll() }
    static func clear() { cache.removeAllObjects(); missing.removeAll() }
}

struct CoverView: View {
    @EnvironmentObject var app: AppModel
    let id: String
    var body: some View {
        let _ = app.coverVersion
        ZStack {
            app.theme.card
            if let img = CoverCache.image(id) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Image(systemName: "gamecontroller.fill").font(.title2).foregroundColor(app.theme.muted)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct ToastOverlay: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        VStack {
            Spacer()
            if let t = app.toast {
                Text(t)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color.black.opacity(0.85))
                    .cornerRadius(20)
                    .padding(.bottom, 100)
                    .padding(.horizontal, 20)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: app.toast)
        .allowsHitTesting(false)
    }
}

struct NotConnectedView: View {
    @EnvironmentObject var app: AppModel
    let text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.slash").font(.largeTitle).foregroundColor(app.theme.muted)
            Text(text).foregroundColor(app.theme.muted).multilineTextAlignment(.center)
        }
        .padding(30)
        .frame(maxWidth: .infinity)
    }
}

/// Сообщение о новой версии. Своё окно, чтобы не конфликтовать с другими alert.
struct UpdateOverlay: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let update = app.availableUpdate {
            ZStack {
                Color.black.opacity(0.6).ignoresSafeArea()
                Card {
                    VStack(spacing: 12) {
                        Text(L("Доступно обновление", "Update available")).font(.headline).foregroundColor(app.theme.text)
                        Text(L("Вышла версия \(update.version). У вас \(AppUpdate.currentVersion).", "Version \(update.version) is out. You have \(AppUpdate.currentVersion)."))
                            .font(.subheadline).foregroundColor(app.theme.muted).multilineTextAlignment(.center)
                        PrimaryButton(title: L("Скачать", "Download"), icon: "arrow.down.circle.fill") {
                            openURL(update.page)
                            app.availableUpdate = nil
                        }
                        SecondaryButton(title: L("Обновить позже", "Update later")) { app.availableUpdate = nil }
                    }
                }
                .frame(maxWidth: 340)
                .padding(24)
            }
        }
    }
}
