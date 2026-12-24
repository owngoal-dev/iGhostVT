//
//  SidebarDivider.swift
//  iGhostVT
//

import UIKit

/// Drags the line between the sidebar and the terminal. A recognizer on the view behind both, not a view over the line:
/// that would swallow the taps meant for the end of a row and for the terminal's first columns.
@MainActor
final class SidebarDivider: NSObject, UIGestureRecognizerDelegate {
    /// The layout on screen, without a sidebar while there is nothing to drag.
    var layout: () -> PaneLayout? = { nil }
    /// The terminal in front, whose selection handles come first.
    var pane: () -> TerminalPaneView? = { nil }
    /// The width while the finger is down, then nil once `onCommit` has it.
    var onDrag: (CGFloat?) -> Void = { _ in }
    var onCommit: (CGFloat) -> Void = { _ in }

    /// VoiceOver's way to it.
    let handle = Handle()

    private let pan = UIPanGestureRecognizer()
    private weak var view: UIView?
    private var startWidth: CGFloat = 0

    init(in view: UIView) {
        self.view = view
        super.init()
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.addTarget(self, action: #selector(panned))
        view.addGestureRecognizer(pan)
        handle.onAdjust = { [weak self] change in
            guard let self, let width = layout()?.sidebar?.width else { return }
            onCommit(SidebarDividerRules.width(start: width, translation: change, isRightToLeft: false))
        }
    }

    private var isRightToLeft: Bool {
        view?.effectiveUserInterfaceLayoutDirection == .rightToLeft
    }

    @objc private func panned() {
        guard let view else { return }
        switch pan.state {
        case .began:
            guard let sidebar = layout()?.sidebar else { return }
            startWidth = sidebar.width
            // Recognizing the drag took 10 points, which the line must not make up for in one jump.
            let travelled = pan.translation(in: view).x
            if abs(travelled) >= 10 {
                pan.setTranslation(CGPoint(x: travelled - copysign(10, travelled), y: 0), in: view)
            }
            onDrag(width)
        case .changed:
            onDrag(width)
        case .ended, .cancelled:
            onCommit(width)
            onDrag(nil)
        default:
            break
        }
    }

    private var width: CGFloat {
        SidebarDividerRules.width(
            start: startWidth,
            translation: pan.translation(in: view).x,
            isRightToLeft: isRightToLeft,
        )
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let view, let layout = layout(), let sidebar = layout.sidebar else { return false }
        let point = touch.location(in: view)
        let distance = isRightToLeft ? sidebar.minX - point.x : point.x - sidebar.maxX
        let isBesideTabStrip = layout.placement == .topStrip && point.y < layout.tabBar.maxY
        guard SidebarDividerRules.accepts(distance: distance, isBesideTabStrip: isBesideTabStrip) else { return false }
        guard distance > 0, let pane = pane() else { return true }
        // The room past the line is for a finger. A mouse hits the line itself, and selects text from the first column on.
        guard touch.type != .indirectPointer else { return false }
        // Anything inside the terminal view is one of the handles of a selection.
        if let hit = touch.view, hit !== pane.terminal, hit.isDescendant(of: pane.terminal) {
            return false
        }
        return !pane.hasSelectionHandle(near: touch.location(in: pane))
    }

    /// Up and down belongs to the list and to the terminal's scrollback, which begin as soon as this one fails.
    func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
        let travelled = pan.translation(in: view)
        return abs(travelled.x) > abs(travelled.y)
    }

    /// Other drags wait, a row's swipe among them. Not taps or long presses: a finger at rest never fails a drag, and
    /// selecting text or lifting a row would never begin.
    func gestureRecognizer(
        _: UIGestureRecognizer,
        shouldBeRequiredToFailBy other: UIGestureRecognizer,
    ) -> Bool {
        other is UIPanGestureRecognizer
    }

    // MARK: - VoiceOver

    /// Lies over the line for VoiceOver alone; no touch reaches it.
    final class Handle: UIView {
        static let width: CGFloat = 20
        private static let step: CGFloat = 20

        fileprivate var onAdjust: (CGFloat) -> Void = { _ in }

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = true
            accessibilityTraits = .adjustable
            accessibilityLabel = String(localized: "Resize Sidebar")
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        /// Wider, whichever side the sidebar is on.
        override func accessibilityIncrement() {
            onAdjust(Self.step)
        }

        override func accessibilityDecrement() {
            onAdjust(-Self.step)
        }
    }
}
