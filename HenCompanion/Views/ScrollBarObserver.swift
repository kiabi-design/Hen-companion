import SwiftUI
import UIKit

/// Следит за прокруткой ближайшего UIScrollView и сообщает: прятать нижнее меню или показать.
@MainActor
final class ScrollProbeView: UIView {
    var onChange: ((Bool) -> Void)?
    private var link: CADisplayLink?
    private weak var scrollView: UIScrollView?
    private var last: CGFloat = 0
    private var accum: CGFloat = 0
    private var barHidden = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { start() } else { stop() }
    }

    private func start() {
        stop()
        let l = CADisplayLink(target: ProbeTarget(self), selector: #selector(ProbeTarget.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    private func findScrollView() -> UIScrollView? {
        var v: UIView? = superview
        while let cur = v {
            if let sv = cur as? UIScrollView { return sv }
            v = cur.superview
        }
        return nil
    }

    func step() {
        guard let sv = scrollView, sv.window != nil else {
            scrollView = findScrollView()
            if let sv = scrollView { last = sv.contentOffset.y }
            return
        }
        let y = sv.contentOffset.y
        let delta = y - last
        if abs(delta) < 0.5 { return }
        last = y
        let top = -sv.adjustedContentInset.top
        let maxY = sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom
        if y <= top + 2 { accum = 0; setHidden(false); return }
        if y > maxY + 1 || y < top { return } // резинка у краёв
        guard sv.isTracking || sv.isDragging || sv.isDecelerating else { return }
        if (delta > 0) != (accum > 0) { accum = 0 }
        accum += delta
        if accum > 26 { setHidden(true) }
        else if accum < -14 { setHidden(false) }
    }

    private func setHidden(_ h: Bool) {
        if h != barHidden {
            barHidden = h
            onChange?(h)
        }
    }
}

@MainActor
final class ProbeTarget: NSObject {
    private weak var owner: ScrollProbeView?
    init(_ owner: ScrollProbeView) { self.owner = owner }
    @objc func tick(_ link: CADisplayLink) {
        guard let o = owner else { link.invalidate(); return }
        o.step()
    }
}

struct ScrollBarObserver: UIViewRepresentable {
    let onChange: (Bool) -> Void
    func makeUIView(context: Context) -> ScrollProbeView {
        let v = ScrollProbeView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        v.onChange = onChange
        return v
    }
    func updateUIView(_ v: ScrollProbeView, context: Context) { v.onChange = onChange }
}

struct HideTabBarOnScroll: ViewModifier {
    @EnvironmentObject var app: AppModel
    func body(content: Content) -> some View {
        let model = app
        return content.background(
            ScrollBarObserver { hidden in
                if model.tabBarHidden != hidden { model.tabBarHidden = hidden }
            }
            .frame(width: 0, height: 0)
        )
    }
}

extension View {
    /// Ставится на содержимое ScrollView: меню прячется при прокрутке вниз.
    func hidesTabBarOnScroll() -> some View { modifier(HideTabBarOnScroll()) }
}

extension View {
    /// Нижний отступ под плавающее меню: последняя строка остаётся над ним.
    func tabBarInset() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 72) }
    }
}
