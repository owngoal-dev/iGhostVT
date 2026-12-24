//
//  TabStripBar.swift
//  iGhostVT
//

import SwiftUI
#if !targetEnvironment(macCatalyst)
    import UIKit.UIGestureRecognizerSubclass
#endif

/// Top bar for regular width: scrollable tab chips when the sidebar is closed, active title when open.
struct TabStripBar: View {
    /// Used by `CatalystWindowChrome` to center traffic lights on this bar.
    static let height: CGFloat = DS.Padding.s + controlSize + DS.Padding.s
    static let controlSize: CGFloat = 40
    static let reorderPressDuration: Double = 0.3

    @ObservedObject var tabManager: TabManager
    @Binding var showsSidebar: Bool
    @State private var window: UIWindow?
    @StateObject private var reorderPacing = TabReorderPacing()
    @Environment(\.windowControlsLeading) private var windowControlsLeading
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var stripWidth: CGFloat = 0
    @State private var chipDrag: ChipDrag?
    #if targetEnvironment(macCatalyst)
        @GestureState private var isChipPressed = false
        @GestureState private var isMovingWindow = false
    #endif

    private static let tearOffDistance: CGFloat = controlSize
    private static let liftedChipScale: CGFloat = 1.04
    private static let tabTransitionSettle: TimeInterval = 0.6

    var body: some View {
        GlassBarContainer(spacing: DS.Padding.s) {
            HStack(spacing: DS.Padding.s) {
                if !showsSidebar {
                    SidebarToggleButton(showsSidebar: $showsSidebar)
                        .barGlass(in: Circle())
                    NewTabMenu(tabManager: tabManager) {
                        BarCircleGlyph("plus", size: Self.controlSize)
                    }
                    .buttonStyle(.plain)
                    .barGlass(in: Circle())
                }

                if tabManager.tabs.isEmpty {
                    // With the sidebar open nothing else is left to hold the bar's height.
                    Color.clear
                        .frame(height: Self.controlSize)
                        .allowsHitTesting(false)
                } else {
                    centerCapsule

                    Menu {
                        TabOverflowMenuContent(tabManager: tabManager, window: window)
                    } label: {
                        BarCircleGlyph("ellipsis", size: Self.controlSize)
                    }
                    .barGlass(in: Circle())
                    .accessibilityLabel("Tab Menu")
                    .glassMaterializes()
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, DS.Padding.s)
            .padding(.leading, windowControlsInset)
            .padding(.top, DS.Padding.s)
            .padding(.bottom, DS.Padding.s)
            .background(WindowDragRegion())
        }
        .buttonStyle(.plain)
        .background(WindowReader(window: $window))
    }

    private var windowControlsInset: CGFloat {
        #if targetEnvironment(macCatalyst)
            showsSidebar ? 0 : CatalystWindowChrome.windowControlsEnd
        #else
            showsSidebar ? 0 : windowControlsLeading
        #endif
    }

    /// Keep one glass capsule mounted across sidebar toggles so Liquid Glass doesn't morph between shapes.
    private var centerCapsule: some View {
        ZStack(alignment: .leading) {
            if showsSidebar {
                if let tab = tabManager.activeTab {
                    HStack(spacing: DS.Padding.s) {
                        ObservedTabTitle(tab: tab)
                        ObservedTabSubtitle(tab: tab)
                    }
                    .accessibilityElement(children: .combine)
                    .padding(.horizontal, DS.Padding.l)
                    .contextMenu {
                        TabContextMenu(tab: tab, tabManager: tabManager, window: window)
                    }
                    // Keyed by tab id so tab switches crossfade instead of morphing text in place.
                    .id(tab.id)
                    .transition(.opacity)
                }
            } else {
                chipStrip
                    .clipShape(Capsule())
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.controlSize, alignment: .leading)
        .background(WindowDragRegion())
        .barGlass(in: Capsule(), interactive: false)
    }

    private var chipStrip: some View {
        GeometryReader { proxy in
            let width = chipLayout(in: proxy.size.width).width
            ScrollViewReader { scroller in
                ChipScroller(isScrollDisabled: chipDrag != nil) {
                    HStack(spacing: DS.Padding.xs) {
                        ForEach(tabManager.tabs) { tab in
                            TabChip(
                                tab: tab,
                                isActive: tab.id == tabManager.activeTabID,
                                showsSelection: tabManager.tabs.count > 1,
                                lift: lift(of: tab),
                                onSelect: { tabManager.activeTabID = tab.id },
                                onClose: { tabManager.requestClose(tab, from: .closeButton) },
                            )
                            .frame(width: width)
                            .onMiddleClick { tabManager.requestClose(tab, from: .middleClick) }
                            .tabDropSlot(tab, in: tabManager, pacing: reorderPacing)
                            #if targetEnvironment(macCatalyst)
                            // Touch screens reserve long-press for reorder; ⋯ exposes the same menu.
                            .contextMenu {
                                TabContextMenu(tab: tab, tabManager: tabManager, window: window)
                            }
                            #endif
                            .offset(x: chipDragOffset(for: tab, pitch: width + DS.Padding.xs))
                            .scaleEffect(chipDrag?.id == tab.id ? Self.liftedChipScale : 1)
                            .zIndex(chipDrag?.id == tab.id ? 1 : 0)
                            // Dragged chip tracks pointer directly; destination switches (`DS.Motion.snappy`) still animate.
                            .transaction { transaction in
                                if let chipDrag, chipDrag.id == tab.id, chipDrag.isMoving,
                                   transaction.animation != DS.Motion.snappy
                                {
                                    transaction.animation = nil
                                }
                            }
                            #if targetEnvironment(macCatalyst)
                            // Must be simultaneous so clicks still reach the chip's Button.
                            .simultaneousGesture(chipGesture(
                                for: tab,
                                pitch: width + DS.Padding.xs,
                                scroller: scroller
                            ))
                            #endif
                            .id(tab.id)
                        }
                    }
                    .padding(DS.Padding.xs)
                    .background(WindowDragRegion())
                    #if !targetEnvironment(macCatalyst)
                        .background(
                            ChipPressRecognizer(
                                onLift: { x in
                                    let pitch = width + DS.Padding.xs
                                    let fromLeading = layoutDirection == .rightToLeft
                                        ? DS.Padding.xs + CGFloat(tabManager.tabs.count) * pitch - x
                                        : x
                                    let index = Int((fromLeading - DS.Padding.xs) / pitch)
                                    guard tabManager.tabs.indices.contains(index) else { return false }
                                    lift(tabManager.tabs[index])
                                    return true
                                },
                                onMove: { translation, location in
                                    guard let tab = liftedTab else { return }
                                    moveLiftedChip(
                                        tab,
                                        by: translation,
                                        over: otherWindow(at: location),
                                        pitch: width + DS.Padding.xs,
                                        scroller: scroller
                                    )
                                },
                                onEnd: { dropped in
                                    if dropped {
                                        dropLiftedChip()
                                    }
                                    settleChipDrag(scroller: scroller)
                                },
                            ),
                        )
                    #endif
                }
                .onAppear {
                    stripWidth = proxy.size.width
                    reveal(with: scroller, animated: false)
                }
                .onChange(of: proxy.size.width) { stripWidth = $0 }
                #if targetEnvironment(macCatalyst)
                    .onChange(of: isChipPressed) { pressed in
                        if !pressed {
                            settleChipDrag(scroller: scroller)
                        }
                    }
                    .onChange(of: isMovingWindow) { moving in
                        if !moving {
                            window?.endWindowMovement()
                        }
                    }
                #endif
                    .onChange(of: tabManager.activeTabID) { _ in reveal(with: scroller, animated: true) }
                    .onChange(of: width) { _ in reveal(with: scroller, animated: false) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: Self.controlSize, alignment: .leading)
    }

    private func lift(of tab: TerminalTab) -> ChipLift? {
        guard let chipDrag, chipDrag.id == tab.id else { return nil }
        switch chipDrag.destination {
        case .strip: return .reordering
        case .newWindow: return .toNewWindow
        case .window: return .toOtherWindow
        }
    }

    /// Resets offset when dragged out of the strip so the tear-off chip isn't clipped at the edge.
    private func chipDragOffset(for tab: TerminalTab, pitch: CGFloat) -> CGFloat {
        guard let chipDrag, chipDrag.id == tab.id, chipDrag.destination == .strip,
              let index = tabManager.tabs.firstIndex(where: { $0.id == tab.id })
        else { return 0 }
        return chipDrag.travel - CGFloat(index - chipDrag.startIndex) * pitch
    }

    /// Long-press lifts for reorder/tear-off; plain drag moves the window on Catalyst or scrolls on touch.
    private func lift(_ tab: TerminalTab) {
        guard chipDrag?.id != tab.id,
              let index = tabManager.tabs.firstIndex(where: { $0.id == tab.id })
        else { return }
        withAnimation(DS.Motion.snappy) {
            chipDrag = ChipDrag(id: tab.id, startIndex: index)
        }
    }

    private var liftedTab: TerminalTab? {
        guard let chipDrag else { return nil }
        return tabManager.tabs.first { $0.id == chipDrag.id }
    }

    private func dropLiftedChip() {
        guard let chipDrag, let tab = liftedTab else { return }
        switch chipDrag.destination {
        case .strip:
            return
        case .newWindow:
            TabWindowMove.moveToNewWindow(tab, from: tabManager, origin: newWindowOrigin())
        case let .window(target):
            TabWindowMove.merge(.init(tab: tab, window: tabManager), into: target)
        }
    }

    #if targetEnvironment(macCatalyst)
        private func chipGesture(for tab: TerminalTab, pitch: CGFloat, scroller: ScrollViewProxy) -> some Gesture {
            let reorder = LongPressGesture(minimumDuration: Self.reorderPressDuration, maximumDistance: 4)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                .updating($isChipPressed) { _, pressed, _ in pressed = true }
                .onChanged { value in
                    guard case let .second(true, drag) = value else { return }
                    lift(tab)
                    if let drag {
                        moveLiftedChip(
                            tab,
                            by: drag.translation,
                            over: windowBarUnderPointer(),
                            pitch: pitch,
                            scroller: scroller
                        )
                    }
                }
                .onEnded { _ in
                    dropLiftedChip()
                    settleChipDrag(scroller: scroller)
                }
            let moveWindow = DragGesture(minimumDistance: 4)
                .updating($isMovingWindow) { _, moving, _ in moving = true }
                .onChanged { _ in window?.dispatchTouchAsWindowMovement() }
            return reorder.exclusively(before: moveWindow)
        }
    #endif

    private func moveLiftedChip(
        _ tab: TerminalTab,
        by translation: CGSize,
        over otherWindow: TabManager?,
        pitch: CGFloat,
        scroller: ScrollViewProxy,
    ) {
        guard let index = tabManager.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        chipDrag?.isMoving = true
        chipDrag?.travel = layoutDirection.leadingToTrailing(translation.width)
        let destination = destination(of: tab, pulledBy: translation.height, over: otherWindow)
        if chipDrag?.destination != destination {
            withAnimation(DS.Motion.snappy) { chipDrag?.destination = destination }
        }
        guard destination == .strip else { return }
        let offset = chipDragOffset(for: tab, pitch: pitch)
        let tabs = tabManager.tabs
        if offset > pitch / 2, index + 1 < tabs.count {
            tabManager.moveTab(tab, toSlotOf: tabs[index + 1])
        } else if offset < -pitch / 2, index > 0 {
            tabManager.moveTab(tab, toSlotOf: tabs[index - 1])
        } else {
            return
        }
        scroller.scrollTo(tab.id)
    }

    private func destination(
        of tab: TerminalTab,
        pulledBy pull: CGFloat,
        over otherWindow: TabManager?,
    ) -> ChipDestination {
        if let otherWindow, TabWindowMove.canMerge(tab) {
            return .window(otherWindow)
        }
        if abs(pull) > Self.tearOffDistance, TabWindowMove.canMove(tab, in: tabManager) {
            return .newWindow
        }
        return .strip
    }

    private func settleChipDrag(scroller: ScrollViewProxy) {
        guard let chipDrag else { return }
        withAnimation(DS.Motion.smooth) {
            self.chipDrag = nil
            scroller.scrollTo(chipDrag.id)
        }
    }

    private func newWindowOrigin() -> CGPoint? {
        #if targetEnvironment(macCatalyst)
            CatalystWindowChrome.pointerLocation.map {
                CGPoint(
                    x: $0.x - CatalystWindowChrome.screenDistance(Self.newWindowGrabOffset.width),
                    y: $0.y + CatalystWindowChrome.screenDistance(Self.newWindowGrabOffset.height),
                )
            }
        #else
            nil
        #endif
    }

    #if targetEnvironment(macCatalyst)
        private func windowBarUnderPointer() -> TabManager? {
            guard let pointer = CatalystWindowChrome.pointerLocation else { return nil }
            if let own = tabManager.windowScene, let frame = CatalystWindowChrome.frame(of: own), frame.contains(pointer) {
                return nil
            }
            return TabWindowMove.otherWindows(than: tabManager).first { other in
                guard let scene = other.windowScene, let frame = CatalystWindowChrome.frame(of: scene) else { return false }
                return CatalystWindowChrome.barContains(pointer, inWindowFrame: frame)
            }
        }

        private static let newWindowGrabOffset = CGSize(
            width: CatalystWindowChrome.windowControlsEnd + DS.Padding.s * 2 + controlSize + 60,
            height: height / 2,
        )
    #else
        /// The window a finger at `location` in this one has moved over, anywhere in it: the touch stays this
        /// window's, and a narrow window has no strip to aim at.
        private func otherWindow(at location: CGPoint) -> TabManager? {
            guard let window, !window.bounds.contains(location), let screen = window.windowScene?.screen else {
                return nil
            }
            let point = window.convert(location, to: screen.coordinateSpace)
            return TabWindowMove.otherWindows(than: tabManager).first { other in
                guard let scene = other.windowScene, scene.screen === screen,
                      scene.activationState == .foregroundActive,
                      let target = scene.windows.first(where: { $0 is TerminalWindow })
                else { return false }
                return target.bounds.contains(target.convert(point, from: screen.coordinateSpace))
            }
        }
    #endif

    /// Scroll now and again after tab transition settles so the scroll view's updated content size
    /// is in place; evaluate `fits` live inside the closure rather than capturing stale body values.
    private func reveal(with scroller: ScrollViewProxy, animated: Bool) {
        let scroll = {
            if chipLayout(in: stripWidth).fits, let first = tabManager.tabs.first {
                scroller.scrollTo(first.id, anchor: .leading)
            } else if let id = tabManager.activeTabID {
                scroller.scrollTo(id)
            }
        }
        if animated {
            withAnimation(DS.Motion.smooth, scroll)
        } else {
            scroll()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tabTransitionSettle) {
            withAnimation(DS.Motion.smooth, scroll)
        }
    }

    private func chipLayout(in stripWidth: CGFloat) -> (width: CGFloat, fits: Bool) {
        let count = CGFloat(max(tabManager.tabs.count, 1))
        let available = stripWidth - DS.Padding.xs * 2 - DS.Padding.xs * (count - 1)
        let width = TabChip.width(sharing: available, among: count)
        return (width, width * count <= available)
    }
}

private struct ChipDrag {
    let id: UUID
    let startIndex: Int
    var travel: CGFloat = 0
    var isMoving = false
    var destination = ChipDestination.strip
}

private enum ChipDestination: Equatable {
    case strip
    case newWindow
    case window(TabManager)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.strip, .strip), (.newWindow, .newWindow): true
        case let (.window(a), .window(b)): a === b
        default: false
        }
    }
}

private enum ChipLift {
    case reordering
    case toNewWindow
    case toOtherWindow

    var trailingSymbol: String {
        switch self {
        case .reordering: "xmark"
        case .toNewWindow: "arrow.up.right"
        case .toOtherWindow: "arrow.down.left"
        }
    }
}

/// Must not observe `tab`: Catalyst hangs the context menu here and re-evaluating on retitle
/// rebuilds an open menu. Title and padlock observe for themselves.
private struct TabChip: View {
    let tab: TerminalTab
    let isActive: Bool
    let showsSelection: Bool
    let lift: ChipLift?
    let onSelect: () -> Void
    let onClose: () -> Void

    static let minimumWidth: CGFloat = 200

    /// Round down to 1/64pt so fitting chips never overflow the scroller by a subpixel.
    static func width(sharing available: CGFloat, among count: CGFloat) -> CGFloat {
        let share = available / count
        guard share >= minimumWidth else { return minimumWidth }
        return (share * 64).rounded(.down) / 64
    }

    var body: some View {
        #if DEBUG
            let _ = BodyTrace.note("TabChip")
        #endif
        Button(action: onSelect) {
            HStack(spacing: DS.Padding.xs) {
                ObservedTabTitle(tab: tab, font: .label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ObservedTabLockBadge(attributes: tab.attributes)
                Button(action: onClose) {
                    ChipTrailingSymbol(name: lift?.trailingSymbol ?? "xmark")
                        .font(DS.Font.captionEmphasis)
                        .foregroundColor(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Circle())
                }
                .accessibilityLabel("Close Tab")
            }
            .padding(.horizontal, DS.Padding.m)
            .frame(height: 32)
            .background(
                Capsule().fill(
                    isActive && showsSelection ? Color.primary.opacity(0.12) : Color.clear,
                ),
            )
            .background {
                if lift != nil {
                    LiftedChipBackground()
                }
            }
            .contentShape(Capsule())
        }
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}

private struct ChipTrailingSymbol: View {
    let name: String

    var body: some View {
        if #available(iOS 17.0, *) {
            Image(systemName: name)
                .contentTransition(.symbolEffect(.replace))
        } else {
            Image(systemName: name)
                .id(name)
                .transition(.opacity)
        }
    }
}

private struct LiftedChipBackground: View {
    @ObservedObject private var theme = AppTheme.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Capsule()
            .fill(theme.background(for: colorScheme))
            .overlay(Capsule().fill(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
    }
}

private struct ChipScroller<Content: View>: View {
    let isScrollDisabled: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        applyScrollBehavior(
            ScrollView(.horizontal, showsIndicators: false) {
                #if targetEnvironment(macCatalyst)
                    content().background(WheelScrollsHorizontally())
                #else
                    content()
                #endif
            },
        )
    }

    @ViewBuilder
    private func applyScrollBehavior(_ view: some View) -> some View {
        #if targetEnvironment(macCatalyst)
            // Hide macOS 26+'s title-bar scroll edge effect, which frosts over the chips.
            if #available(iOS 26.0, *) {
                view
                    .scrollEdgeEffectHidden()
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            } else {
                view
            }
        #else
            if #available(iOS 16.4, *) {
                view
                    .scrollDisabled(isScrollDisabled)
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            } else if #available(iOS 16.0, *) {
                view.scrollDisabled(isScrollDisabled)
            } else {
                view
            }
        #endif
    }
}

extension UIView {
    /// Detaches `gesture` from `previous` and, while in a window, attaches it to the nearest ancestor `UIScrollView`.
    func attachScrollViewGesture(_ gesture: UIGestureRecognizer, replacing previous: UIScrollView?) -> UIScrollView? {
        previous?.removeGestureRecognizer(gesture)
        guard window != nil else { return nil }
        var ancestor = superview
        while let view = ancestor, !(view is UIScrollView) {
            ancestor = view.superview
        }
        let target = ancestor as? UIScrollView
        target?.addGestureRecognizer(gesture)
        return target
    }
}

#if !targetEnvironment(macCatalyst)
    /// Attaches to the strip's `UIScrollView` and requires pan/tap recognizers to wait for it to fail,
    /// cleanly separating swipe-scroll, tap-select, and long-press reorder without blocking touches.
    private struct ChipPressRecognizer: UIViewRepresentable {
        let onLift: (CGFloat) -> Bool
        /// The travel, and where in the window the finger is.
        let onMove: (CGSize, CGPoint) -> Void
        let onEnd: (Bool) -> Void

        func makeUIView(context: Context) -> PressView {
            PressView(coordinator: context.coordinator)
        }

        func updateUIView(_: PressView, context: Context) {
            context.coordinator.parent = self
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(parent: self)
        }

        @MainActor
        final class Coordinator: NSObject, UIGestureRecognizerDelegate {
            var parent: ChipPressRecognizer

            init(parent: ChipPressRecognizer) {
                self.parent = parent
            }

            @objc func pressed(_ press: ChipPress) {
                switch press.state {
                case .began, .changed:
                    parent.onMove(press.translation, press.location(in: nil))
                case .ended:
                    parent.onEnd(true)
                case .cancelled:
                    parent.onEnd(false)
                default:
                    break
                }
            }

            func gestureRecognizer(
                _ gestureRecognizer: UIGestureRecognizer,
                shouldBeRequiredToFailBy other: UIGestureRecognizer,
            ) -> Bool {
                other !== gestureRecognizer
            }
        }

        final class PressView: UIView {
            private let coordinator: Coordinator
            private weak var scrollView: UIScrollView?
            private lazy var press: ChipPress = {
                let press = ChipPress(target: coordinator, action: #selector(Coordinator.pressed(_:)))
                press.cancelsTouchesInView = false
                press.delegate = coordinator
                press.onLift = { [weak coordinator] x in coordinator?.parent.onLift(x) ?? false }
                press.onSettle = { [weak coordinator] in coordinator?.parent.onEnd(false) }
                return press
            }()

            init(coordinator: Coordinator) {
                self.coordinator = coordinator
                super.init(frame: .zero)
                isUserInteractionEnabled = false
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) {
                fatalError("init(coder:) is not supported")
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                scrollView = attachScrollViewGesture(press, replacing: scrollView)
            }
        }

        /// Stays `.possible` while merely lifted so competing recognizers wait, beginning only once moved.
        final class ChipPress: UIGestureRecognizer {
            var onLift: ((CGFloat) -> Bool)?
            var onSettle: (() -> Void)?
            private(set) var translation: CGSize = .zero
            private var start: CGPoint = .zero
            private var isLifted = false
            private var isCarried = false
            private var pressX: CGFloat = 0
            private var liftTimer: Timer?

            private static let holdSlop: CGFloat = 10
            private static let carryDistance: CGFloat = 6

            override func touchesBegan(_ touches: Set<UITouch>, with _: UIEvent) {
                guard touches.count == 1, numberOfTouches == 1, let touch = touches.first, let view else {
                    state = .failed
                    return
                }
                start = touch.location(in: view.superview)
                pressX = touch.location(in: view).x
                liftTimer?.invalidate()
                liftTimer = Timer.scheduledTimer(
                    timeInterval: TabStripBar.reorderPressDuration,
                    target: self,
                    selector: #selector(liftTimerFired),
                    userInfo: nil,
                    repeats: false,
                )
            }

            @objc private func liftTimerFired() {
                guard state == .possible else { return }
                isLifted = onLift?(pressX) ?? false
                if !isLifted {
                    state = .failed
                }
            }

            override func touchesMoved(_ touches: Set<UITouch>, with _: UIEvent) {
                guard let touch = touches.first, let view else { return }
                let location = touch.location(in: view.superview)
                translation = CGSize(width: location.x - start.x, height: location.y - start.y)
                let distance = hypot(translation.width, translation.height)
                switch state {
                case .possible where !isLifted:
                    if distance > Self.holdSlop {
                        state = .failed
                    }
                case .possible:
                    if distance > Self.carryDistance {
                        isCarried = true
                        state = .began
                    }
                case .began, .changed:
                    state = .changed
                default:
                    break
                }
            }

            override func touchesEnded(_: Set<UITouch>, with _: UIEvent) {
                state = state == .began || state == .changed ? .ended : .failed
            }

            override func touchesCancelled(_: Set<UITouch>, with _: UIEvent) {
                state = state == .began || state == .changed ? .cancelled : .failed
            }

            override func reset() {
                super.reset()
                liftTimer?.invalidate()
                liftTimer = nil
                if isLifted, !isCarried {
                    onSettle?()
                }
                isLifted = false
                isCarried = false
                translation = .zero
            }
        }
    }
#endif

#if targetEnvironment(macCatalyst)
    /// Translates discrete mouse-wheel vertical steps into horizontal travel on the strip's `UIScrollView`.
    private struct WheelScrollsHorizontally: UIViewRepresentable {
        func makeUIView(context _: Context) -> WheelView {
            WheelView()
        }

        func updateUIView(_: WheelView, context _: Context) {}

        final class WheelView: UIView, UIGestureRecognizerDelegate {
            private weak var scrollView: UIScrollView?
            private lazy var wheel: UIPanGestureRecognizer = {
                let wheel = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
                wheel.allowedScrollTypesMask = .discrete
                wheel.allowedTouchTypes = []
                wheel.delegate = self
                return wheel
            }()

            override func didMoveToWindow() {
                super.didMoveToWindow()
                scrollView = attachScrollViewGesture(wheel, replacing: scrollView)
            }

            @objc private func scrolled(_ wheel: UIPanGestureRecognizer) {
                guard let scrollView else { return }
                let step = wheel.translation(in: scrollView)
                wheel.setTranslation(.zero, in: scrollView)
                let travel = abs(step.y) > abs(step.x) ? -step.y : -step.x
                let limit = max(0, scrollView.contentSize.width - scrollView.bounds.width)
                let x = min(limit, max(0, scrollView.contentOffset.x + travel))
                scrollView.setContentOffset(CGPoint(x: x, y: scrollView.contentOffset.y), animated: false)
            }

            func gestureRecognizer(
                _: UIGestureRecognizer,
                shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer,
            ) -> Bool {
                true
            }
        }
    }
#endif
