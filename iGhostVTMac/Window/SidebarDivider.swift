//
//  SidebarDivider.swift
//  iGhostVT
//

import AppKit

/// The line between the sidebar and the terminals, and the few points around it that drag it.
final class SidebarDivider: NSView {
    private static let reachOverSidebar: CGFloat = 5
    private static let reachOverTerminal: CGFloat = 4
    private static let slop: CGFloat = 2
    private static let step: Double = 15

    /// The width a drag is at. It is kept once the button goes up; nil from then on.
    var onDrag: (Double?) -> Void = { _ in }

    private let interface: WindowInterfaceState
    private let line = NSView()
    private var press: NSEvent?
    /// Nil until the press has moved.
    private var draggedWidth: Double?

    init(interface: WindowInterfaceState) {
        self.interface = interface
        super.init(frame: .zero)
        wantsLayer = true
        line.wantsLayer = true
        line.alphaValue = 0.5
        addSubview(line)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityOrientation(.vertical)
        setAccessibilityLabel(String(localized: "Resize Sidebar"))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var isMirrored: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// `x`: the sidebar's edge, in the superview.
    func place(at x: CGFloat, height: CGFloat) {
        let left = isMirrored ? Self.reachOverTerminal : Self.reachOverSidebar
        frame = NSRect(x: x - left, y: 0, width: Self.reachOverSidebar + Self.reachOverTerminal, height: height)
        // On the sidebar's side of its edge.
        line.frame = NSRect(x: isMirrored ? left : left - 1, y: 0, width: 1, height: height)
    }

    override var isFlipped: Bool {
        true
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        line.layer?.backgroundColor = AppTheme.shared.hairlineColor.cgColor
    }

    // MARK: - Dragging

    /// Beside the tab strip only the sidebar's half: the strip's first button begins right there.
    private var grips: [NSRect] {
        let bar = TabStripView.height
        let sidebarHalf = NSRect(
            x: isMirrored ? Self.reachOverTerminal : 0,
            y: 0,
            width: Self.reachOverSidebar,
            height: bar,
        )
        return [sidebarHalf, NSRect(x: 0, y: bar, width: bounds.width, height: max(0, bounds.height - bar))]
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let event = NSApp.currentEvent, isMeant(by: event) else { return nil }
        let point = convert(point, from: superview)
        return grips.contains { $0.contains(point) } ? self : nil
    }

    /// Everything but the left button is for what lies under the line: a row's menu, its middle click, scrolling.
    private func isMeant(by event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown: !event.modifierFlags.contains(.control)
        // AppKit shows a view's cursor only where the view takes the hit.
        case .leftMouseUp, .mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate: true
        default: false
        }
    }

    override func resetCursorRects() {
        for grip in grips {
            addCursorRect(grip, cursor: .resizeLeftRight)
        }
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func mouseDown(with event: NSEvent) {
        press = event
        // The pointer gets ahead of the line, onto views with cursors of their own.
        window?.disableCursorRects()
        NSCursor.resizeLeftRight.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let translation = event.locationInWindow.x - press.locationInWindow.x
        guard draggedWidth != nil || abs(translation) >= Self.slop else { return }
        let scale = WindowInterfaceState.scale
        let width = (scale * SidebarDividerRules.width(
            start: interface.sidebarWidth / scale,
            translation: translation / scale,
            isRightToLeft: isMirrored,
        )).rounded()
        guard width != draggedWidth else { return }
        draggedWidth = width
        onDrag(width)
    }

    override func mouseUp(with event: NSEvent) {
        guard let press else { return }
        self.press = nil
        window?.enableCursorRects()
        window?.invalidateCursorRects(for: self)
        if let draggedWidth {
            self.draggedWidth = nil
            interface.sidebarWidth = draggedWidth
            onDrag(nil)
        } else {
            click(from: press, to: event)
        }
    }

    /// It was no drag, so it was for the row or the terminal under the line.
    private func click(from press: NSEvent, to release: NSEvent) {
        guard let superview else { return }
        let point = superview.convert(press.locationInWindow, from: nil)
        let below = superview.subviews.reversed().lazy
            .filter { $0 !== self && !$0.isHidden }
            .compactMap { $0.hitTest(point) }
            .first
        below?.mouseDown(with: press)
        below?.mouseUp(with: release)
    }

    // MARK: - VoiceOver

    override func accessibilityValue() -> Any? {
        NSNumber(value: interface.sidebarWidth)
    }

    override func accessibilityPerformIncrement() -> Bool {
        interface.sidebarWidth += Self.step
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        interface.sidebarWidth -= Self.step
        return true
    }
}
