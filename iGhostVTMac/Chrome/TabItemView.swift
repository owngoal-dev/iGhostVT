//
//  TabItemView.swift
//  iGhostVT
//

import AppKit
import Combine

/// One tab wherever tabs are listed: a single thing to click, to right-click and to read aloud, whatever is drawn in
/// it.
class TabItemView: NSView {
    let tabManager: TabManager
    let interface: WindowInterfaceState
    let closeButton: GlyphButton
    let lockBadge = TabLockBadgeView()
    private(set) var tab: TerminalTab?

    var isActive = false {
        didSet {
            if isActive != oldValue {
                activeStateDidChange()
            }
        }
    }

    /// Its tab is gone and it only fades out: a click is for whatever takes its place.
    var isLeaving = false

    /// The left button went down here, and has neither come up nor moved off yet.
    var press: NSEvent?

    /// How far a press may wander and still be a click.
    private static let clickSlop: CGFloat = 4
    private var lockObservation: AnyCancellable?
    private var isMiddlePressed = false

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        closeButton = GlyphButton("xmark", label: String(localized: "Close Tab"))
        super.init(frame: .zero)
        wantsLayer = true
        closeButton.onPress = { [weak self] in self?.requestClose(from: .closeButton) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    func show(_ tab: TerminalTab) {
        guard tab !== self.tab else { return }
        self.tab = tab
        lockObservation = tab.attributes.$lock.removeDuplicates().sink { [weak self] lock in
            self?.lockBadge.lock = lock
            self?.lockDidChange(lock)
        }
    }

    /// `isActive` was written.
    func activeStateDidChange() {}

    /// The badge already shows `lock`, which the tab itself does not have yet.
    func lockDidChange(_: TabLock?) {
        needsLayout = true
    }

    /// What a click does.
    func select() {
        guard let tab else { return }
        tabManager.activate(tab)
    }

    func requestClose(from origin: TabManager.TabCloseOrigin) {
        guard let tab else { return }
        tabManager.requestClose(tab, from: origin)
    }

    // MARK: - Pointer

    /// Labels and badges are only drawing; the close button is the one part with a click of its own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isLeaving, let hit = super.hitTest(point) else { return nil }
        return hit === closeButton ? hit : self
    }

    override func menu(for _: NSEvent) -> NSMenu? {
        tab.map { TabMenu.menu(for: $0, in: tabManager, interface: interface) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            press = event
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let start = press.locationInWindow, now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) >= Self.clickSlop else { return }
        self.press = nil
        pulled(from: press)
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        press = nil
        if holds(event) {
            select()
        }
    }

    /// The press turned into a drag.
    func pulled(from _: NSEvent) {}

    /// Overridden to false where the middle button does nothing.
    var closesOnMiddleClick: Bool {
        true
    }

    override func otherMouseDown(with event: NSEvent) {
        guard closesOnMiddleClick, event.buttonNumber == 2 else { return super.otherMouseDown(with: event) }
        isMiddlePressed = true
    }

    override func otherMouseUp(with event: NSEvent) {
        guard isMiddlePressed, event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
        isMiddlePressed = false
        if holds(event) {
            requestClose(from: .middleClick)
        }
    }

    func holds(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }

    // MARK: - VoiceOver

    /// Read when asked, so it is never a title behind.
    var spokenParts: [String] {
        tab.map { [TitleGlyphs.asText($0.displayTitle), $0.secondaryTitle] } ?? []
    }

    override func accessibilityLabel() -> String? {
        spokenParts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    override func accessibilityValue() -> Any? {
        guard let tab, tab.isRemote else { return nil }
        return tab.remoteHostName ?? String(localized: "Remote")
    }

    override func isAccessibilitySelected() -> Bool {
        isActive
    }

    override func accessibilityChildren() -> [Any]? {
        [lockBadge, closeButton].filter { $0.superview === self && !$0.isHidden }
    }

    override func accessibilityPerformPress() -> Bool {
        select()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let tab else { return false }
        return TabMenu.menu(for: tab, in: tabManager, interface: interface)
            .popUp(positioning: nil, at: NSPoint(x: bounds.midX, y: bounds.midY), in: self)
    }
}
