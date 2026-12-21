import SwiftUI
import UIKit

/// Состояние нижнего меню отдельно от AppModel, чтобы прокрутка не перерисовывала всё приложение.
@MainActor
final class TabBarState: ObservableObject {
    @Published var hidden = false
}

/// Следит за прокруткой ближайшего UIScrollView через KVO: без таймеров, работает только во время прокрутки.
@MainActor
final class ScrollProbeView: UIView {
    var onChange: ((Bool) -> Void)?
    private var observation: NSKeyValueObservation?
    private var last: CGFloat = 0
    private var accum: CGFloat = 0

    override func didMoveToWindow() {
        super.didMoveToWindow()
        observation = nil
        if window != nil {
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }
    }

    private func attach() {
        var v: UIView? = superview
        while let cur = v {
            if let sv = cur as? UIScrollView {
                last = sv.contentOffset.y
                observation = sv.observe(\.contentOffset) { [weak self] sv, _ in
                    MainActor.assumeIsolated { self?.step(sv) }
                }
                return
            }
            v = cur.superview
        }
    }

    private func step(_ sv: UIScrollView) {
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
        // Не меняем состояние SwiftUI прямо во время layout.
        DispatchQueue.main.async { [weak self] in self?.onChange?(h) }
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
    @EnvironmentObject var bar: TabBarState
    func body(content: Content) -> some View {
        let state = bar
        return content.background(
            ScrollBarObserver { hidden in
                if state.hidden != hidden { state.hidden = hidden }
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
        safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 98) }
    }
}
