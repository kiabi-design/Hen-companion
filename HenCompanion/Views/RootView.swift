import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var app: AppModel
    @State private var tab = 0
    @State private var visited: Set<Int> = [0]
    @StateObject private var bar = TabBarState()

    private var items: [(String, String)] {
        [
        (L("Главная", "Home"), "house"),
        (L("Библиотека", "Library"), "square.grid.2x2"),
        (L("Трофеи", "Trophies"), "trophy"),
        (L("Захваты", "Captures"), "photo.on.rectangle"),
        (L("Payload'ы", "Payloads"), "bolt"),
        (L("Ещё", "More"), "ellipsis.circle")
        ]
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                page(0) { HomeView() }
                page(1) { LibraryView() }
                page(2) { TrophiesView() }
                page(3) { CapturesView() }
                page(4) { PayloadsView() }
                page(5) { MoreView() }
            }
            tabBar
        }
        .environmentObject(bar)
        .background(app.theme.bg.ignoresSafeArea())
        .tint(app.theme.accent)
        .preferredColorScheme(.dark)
        // Перетаскивание файлов из «Файлов» и других приложений.
        .onDrop(of: [.data, .item], isTargeted: nil) { providers in
            app.receiveDrop(providers)
            return true
        }
        .sheet(item: $app.incomingPkg) { pkg in
            NavigationStack { InstallView(initialPkg: pkg.url) }
                .environmentObject(app)
                .environmentObject(bar)
                .preferredColorScheme(.dark)
                .onDisappear { removeTemporaryCopy(pkg.url) }
        }
        .overlay(UpdateOverlay())
        .overlay(ToastOverlay())
        .task { await app.checkForUpdate(manual: false) }
        .task {
            if !app.ip.isEmpty && !app.connected { await app.connect() }
        }
    }

    private func page<C: View>(_ index: Int, @ViewBuilder _ content: () -> C) -> some View {
        // Вкладка создаётся только после первого открытия.
        ZStack {
            if visited.contains(index) { NavigationStack { content() } }
        }
            .opacity(tab == index ? 1 : 0)
            .allowsHitTesting(tab == index)
            .accessibilityHidden(tab != index)
            .zIndex(tab == index ? 1 : 0)
    }

    private var tabBar: some View {
        LiquidTabBar(items: items, selected: tab, theme: app.theme) { i in
            visited.insert(i)
            tab = i
            bar.hidden = false
        }
        .padding(.horizontal, 16)   // те же поля, что у карточек
        .padding(.bottom, 4)
        .offset(y: bar.hidden ? 150 : 0)
        .opacity(bar.hidden ? 0 : 1)
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: bar.hidden)
    }
}

/// Панель с выемкой и кружком. Тап переносит кружок, при перетаскивании он идёт за пальцем.
struct LiquidTabBar: View {
    let items: [(String, String)]
    let selected: Int
    let theme: Theme
    let onSelect: (Int) -> Void

    private static let spring = Animation.spring(response: 0.42, dampingFraction: 0.74)
    @GestureState(resetTransaction: Transaction(animation: LiquidTabBar.spring)) private var fingerX: CGFloat?

    private let barHeight: CGFloat = 66
    private let bubble: CGFloat = 52
    private let inset: CGFloat = 47   // от края до центра крайнего значка

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let step = (width - inset * 2) / CGFloat(max(items.count - 1, 1))
            let clamp = { (x: CGFloat) in min(max(x, inset), width - inset) }
            let index = { (x: CGFloat) in Int(((clamp(x) - inset) / step).rounded()) }
            let x = fingerX.map(clamp) ?? (inset + step * CGFloat(selected))
            let active = fingerX.map(index) ?? selected
            let top = bubble / 2
            let shape = NotchedBar(notchX: x)

            ZStack(alignment: .topLeading) {
                // Полупрозрачное стекло в цветах темы: содержимое под меню видно.
                shape.fill(.ultraThinMaterial)
                    .opacity(0.8)
                    .overlay(shape.fill(LinearGradient(
                        colors: [theme.accent.opacity(0.30), theme.card.opacity(0.35), theme.accent.opacity(0.18)],
                        startPoint: .leading, endPoint: .trailing)))
                    .overlay(shape.stroke(theme.accent.opacity(0.55), lineWidth: 1))
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
                    .frame(height: barHeight)
                    .offset(y: top)

                ForEach(items.indices, id: \.self) { i in
                    let cx = inset + step * CGFloat(i)
                    Image(systemName: items[i].1)
                        .font(.system(size: 20))
                        .foregroundColor(theme.text.opacity(0.9))
                        .opacity(i == active ? 0 : 1)
                        .frame(width: step, height: barHeight)
                        .position(x: cx, y: top + barHeight / 2)
                        .accessibilityLabel(items[i].0)
                        .accessibilityAddTraits(i == selected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { select(i) }
                }

                Text(items[active].0)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(theme.text)
                    .fixedSize()
                    .position(x: x, y: top + barHeight - 14)
                    .accessibilityHidden(true)

                Circle()
                    .fill(LinearGradient(colors: [theme.accent, theme.accent.opacity(0.7)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 1))
                    .overlay(Image(systemName: items[active].1).font(.system(size: 21, weight: .medium)).foregroundColor(.white))
                    .frame(width: bubble, height: bubble)
                    .position(x: x, y: top)
                    .accessibilityHidden(true)
            }
            // Касания ловят только панель и кружок, пустое место над панелью остаётся списку.
            .contentShape(TouchArea(top: top, bubbleX: x))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($fingerX) { value, state, transaction in
                        transaction.animation = .interactiveSpring(response: 0.28, dampingFraction: 0.8)
                        state = value.location.x
                    }
                    .onEnded { select(index($0.location.x)) }
            )
        }
        .frame(height: barHeight + bubble / 2)
        .frame(maxWidth: 520)
    }

    private func select(_ i: Int) {
        if i != selected { UISelectionFeedbackGenerator().selectionChanged() }
        withAnimation(Self.spring) { onSelect(i) }
    }
}

private struct TouchArea: Shape {
    let top: CGFloat
    let bubbleX: CGFloat
    func path(in rect: CGRect) -> Path {
        var p = Path(CGRect(x: 0, y: top, width: rect.width, height: rect.height - top))
        p.addEllipse(in: CGRect(x: bubbleX - top, y: 0, width: top * 2, height: top * 2))
        return p
    }
}

/// Скруглённый прямоугольник с плавной выемкой под кружок.
private struct NotchedBar: Shape {
    var notchX: CGFloat
    var animatableData: CGFloat {
        get { notchX }
        set { notchX = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let r: CGFloat = 16   // как скругление Card
        let w = rect.width, h = rect.height, x = notchX
        // У крайних значков плечо выемки короче, чтобы не налезать на угол.
        let left = min(40, max(31, x - r))
        let right = min(40, max(31, w - x - r))
        let cornerL = max(0, min(r, x - left))
        let cornerR = max(0, min(r, w - x - right))
        var p = Path()
        p.move(to: CGPoint(x: cornerL, y: 0))
        p.addLine(to: CGPoint(x: x - left, y: 0))
        p.addCurve(to: CGPoint(x: x - 30, y: 9), control1: CGPoint(x: x - 32, y: 0), control2: CGPoint(x: x - 31, y: 4))
        p.addCurve(to: CGPoint(x: x, y: 33), control1: CGPoint(x: x - 25, y: 24), control2: CGPoint(x: x - 14, y: 33))
        p.addCurve(to: CGPoint(x: x + 30, y: 9), control1: CGPoint(x: x + 14, y: 33), control2: CGPoint(x: x + 25, y: 24))
        p.addCurve(to: CGPoint(x: x + right, y: 0), control1: CGPoint(x: x + 31, y: 4), control2: CGPoint(x: x + 32, y: 0))
        p.addLine(to: CGPoint(x: w - cornerR, y: 0))
        p.addQuadCurve(to: CGPoint(x: w, y: cornerR), control: CGPoint(x: w, y: 0))
        p.addLine(to: CGPoint(x: w, y: h - r))
        p.addQuadCurve(to: CGPoint(x: w - r, y: h), control: CGPoint(x: w, y: h))
        p.addLine(to: CGPoint(x: r, y: h))
        p.addQuadCurve(to: CGPoint(x: 0, y: h - r), control: CGPoint(x: 0, y: h))
        p.addLine(to: CGPoint(x: 0, y: cornerL))
        p.addQuadCurve(to: CGPoint(x: cornerL, y: 0), control: CGPoint(x: 0, y: 0))
        p.closeSubpath()
        return p
    }
}

struct MoreView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        List {
            Section {
                NavigationLink { FilesView() } label: { Label(L("Файлы PS4 (FTP)", "PS4 Files (FTP)"), systemImage: "folder.fill") }
                NavigationLink { ModsView() } label: { Label(L("Моды, плагины и читы", "Mods, plugins and cheats"), systemImage: "puzzlepiece.extension.fill") }
                NavigationLink { InstallView() } label: { Label(L("Установка .pkg", "Install .pkg"), systemImage: "square.and.arrow.down.fill") }
                NavigationLink { SystemView() } label: { Label(L("Система и температура", "System and temperature"), systemImage: "thermometer.medium") }
            }
            Section {
                NavigationLink { LogView() } label: { Label(L("Журнал и технический отчёт", "Log and technical report"), systemImage: "doc.text.fill") }
                NavigationLink { SettingsView() } label: { Label(L("Настройки", "Settings"), systemImage: "gearshape.fill") }
            }
        }
        .listRowBackground(app.theme.card)
        .scrollContentBackground(.hidden)
        .tabBarInset()
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle(L("Ещё", "More"))
    }
}
