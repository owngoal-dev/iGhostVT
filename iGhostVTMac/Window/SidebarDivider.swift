//
//  SidebarDivider.swift
//  iGhostVT
//

import AppKit

/// The line between the sidebar and the terminals, and the few points around it that drag it.
final class SidebarDivider: NSView {
    private static let reachOverSidebar: CGFloat = 5
    private static let reachOverTerminal: CGFloat = 4
    private static let step: Double = 15

    private let interface: WindowInterfaceState
    private let line = NSView()
    /// The width and the pointer, both as the drag began, in the window: this view moves with the drag.
    private var drag: (width: Double, x: CGFloat)?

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

    private var isRightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// `x`: the sidebar's edge, in the superview.
    func place(at x: CGFloat, height: CGFloat) {
        let left = isRightToLeft ? Self.reachOverTerminal : Self.reachOverSidebar
        frame = NSRect(x: x - left, y: 0, width: Self.reachOverSidebar + Self.reachOverTerminal, height: height)
        // On the sidebar's side of its edge.
        line.frame = NSRect(x: isRightToLeft ? left : left - 1, y: 0, width: 1, height: height)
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
            x: isRightToLeft ? Self.reachOverTerminal : 0,
            y: 0,
            width: Self.reachOverSidebar,
            height: bar,
        )
        return [sidebarHalf, NSRect(x: 0, y: bar, width: bounds.width, height: max(0, bounds.height - bar))]
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let point = convert(point, from: superview)
        return !isHidden && grips.contains { $0.contains(point) } ? self : nil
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
        drag = (interface.sidebarWidth, event.locationInWindow.x)
        // The pointer gets ahead of the line, onto views with cursors of their own.
        window?.disableCursorRects()
        NSCursor.resizeLeftRight.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let scale = WindowInterfaceState.scale
        interface.sidebarWidth = scale * SidebarDividerRules.width(
            start: drag.width / scale,
            translation: (event.locationInWindow.x - drag.x) / scale,
            isRightToLeft: isRightToLeft,
        )
    }

    override func mouseUp(with _: NSEvent) {
        endDrag()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        drag = nil
    }

    private func endDrag() {
        guard drag != nil else { return }
        drag = nil
        window?.enableCursorRects()
        window?.invalidateCursorRects(for: self)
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
