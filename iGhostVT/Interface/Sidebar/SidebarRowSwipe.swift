#if !targetEnvironment(macCatalyst)
    import SwiftUI
    import UIKit

    extension View {
        /// A phone's sidebar row: swiped toward the leading edge it closes its tab, toward the trailing edge it locks or
        /// unlocks it. Released short of `SidebarRowSwipe.commitDistance`, it only slides back.
        @ViewBuilder
        func sidebarRowSwipe(_ attributes: TabAttributes, onClose: @escaping () -> Void) -> some View {
            if SidebarRowSwipe.isAvailable {
                modifier(SidebarRowSwipe(attributes: attributes, onClose: onClose))
            } else {
                self
            }
        }
    }

    struct SidebarRowSwipe: ViewModifier {
        static let isAvailable = UIDevice.current.userInterfaceIdiom == .phone
        private static let commitDistance: CGFloat = 72

        @ObservedObject var attributes: TabAttributes
        let onClose: () -> Void
        /// Along the reading direction: positive uncovers the lock, negative the trash.
        @State private var travel: CGFloat = 0
        @Environment(\.layoutDirection) private var layoutDirection

        func body(content: Content) -> some View {
            content
                .offset(x: travel)
                .background(alignment: travel > 0 ? .leading : .trailing) {
                    if travel != 0 {
                        uncovered
                    }
                }
                .background(
                    HorizontalPan(
                        onMove: { move(to: layoutDirection.leadingToTrailing($0)) },
                        onEnd: end,
                    ),
                )
                .accessibilityAction(named: Text("Close Tab"), onClose)
                .accessibilityAction(named: Text(attributes.isLocked ? "Unlock Tab" : "Lock Tab"), toggleLock)
        }

        private var uncovered: some View {
            RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous)
                .fill(travel > 0 ? Color.accentColor : Color.red)
                .opacity(commits ? 1 : 0.5)
                .overlay {
                    Image(systemName: travel > 0 ? (attributes.isLocked ? "lock.open.fill" : "lock.fill") : "trash.fill")
                        .font(DS.Font.labelEmphasis)
                        .foregroundColor(.white)
                        .fixedSize()
                }
                .frame(width: max(0, abs(travel) - DS.Padding.xs))
                .clipped()
                .accessibilityHidden(true)
        }

        private var commits: Bool {
            abs(travel) >= Self.commitDistance
        }

        private func move(to translation: CGFloat) {
            // Past the point where it takes effect, the row follows the finger less and less.
            let excess = max(0, abs(translation) - Self.commitDistance)
            let distance = min(abs(translation), Self.commitDistance) + excess / 4
            let committed = commits
            travel = translation < 0 ? -distance : distance
            if commits != committed {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }

        private func end(isCancelled: Bool) {
            let action: (() -> Void)? = isCancelled || !commits ? nil : travel > 0 ? toggleLock : onClose
            withAnimation(DS.Motion.snappy) { travel = 0 }
            action?()
        }

        private func toggleLock() {
            withAnimation(DS.Motion.snappy) { attributes.isLocked.toggle() }
        }
    }

    /// A pan on the enclosing scroll view that begins only for a sideways drag on this view, so the list still scrolls and
    /// a row still lifts under a long press.
    private struct HorizontalPan: UIViewRepresentable {
        let onMove: (CGFloat) -> Void
        let onEnd: (_ isCancelled: Bool) -> Void

        func makeUIView(context _: Context) -> PanView {
            PanView()
        }

        func updateUIView(_ view: PanView, context _: Context) {
            view.onMove = onMove
            view.onEnd = onEnd
        }

        final class PanView: UIView, UIGestureRecognizerDelegate {
            var onMove: (CGFloat) -> Void = { _ in }
            var onEnd: (_ isCancelled: Bool) -> Void = { _ in }
            private weak var scrollView: UIScrollView?
            private lazy var pan: UIPanGestureRecognizer = {
                let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
                pan.maximumNumberOfTouches = 1
                pan.delegate = self
                return pan
            }()

            init() {
                super.init(frame: .zero)
                isUserInteractionEnabled = false
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) {
                fatalError("init(coder:) is not supported")
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                scrollView = attachScrollViewGesture(pan, replacing: scrollView)
            }

            @objc private func panned() {
                switch pan.state {
                case .began, .changed: onMove(pan.translation(in: self).x)
                case .ended: onEnd(false)
                case .cancelled, .failed: onEnd(true)
                default: break
                }
            }

            override func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
                let translation = pan.translation(in: self)
                guard abs(translation.x) > abs(translation.y) else { return false }
                let location = pan.location(in: self)
                return bounds.contains(CGPoint(x: location.x - translation.x, y: location.y - translation.y))
            }

            func gestureRecognizer(
                _: UIGestureRecognizer,
                shouldBeRequiredToFailBy other: UIGestureRecognizer,
            ) -> Bool {
                other === scrollView?.panGestureRecognizer
            }
        }
    }
#endif
