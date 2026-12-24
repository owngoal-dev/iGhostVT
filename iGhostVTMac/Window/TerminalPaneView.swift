//
//  TerminalPaneView.swift
//  iGhostVT
//

import AppKit
import Combine

/// One tab's terminal, what covers it when its session is not running, and the note that a lock went on or off.
final class TerminalPaneView: NSView {
    let tab: TerminalTab
    private let terminal: LockableTerminalView
    private let status: SessionStatusView
    private let lockNote = LockNoteView()
    private var subscriptions: Set<AnyCancellable> = []

    /// `onFocusChange`: this tab may take the keyboard now, or has to give it up.
    init(tab: TerminalTab, onCloseTab: @escaping () -> Void, onFocusChange: @escaping () -> Void) {
        self.tab = tab
        terminal = tab.mountedTerminalView()
        status = SessionStatusView(tab: tab, onCloseTab: onCloseTab)
        super.init(frame: .zero)
        isHidden = true
        addSubview(terminal)
        addSubview(status)
        addSubview(lockNote)

        // Both are sent ahead of the change, and the keyboard goes by what the tab says of itself.
        let lockChanges = tab.attributes.$lock.dropFirst().removeDuplicates()
        lockChanges.sink { [weak self] lock in
            self?.lockNote.show(lock)
        }.store(in: &subscriptions)
        lockChanges.map { _ in }
            .merge(with: tab.store.$status.dropFirst().map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                if self?.isActive == true {
                    onFocusChange()
                }
            }.store(in: &subscriptions)
        tab.store.$status.sink { [weak tab] status in
            switch status {
            case .failed, .elsewhere: tab?.search.dismiss()
            case .idle, .connecting, .connected: break
            }
        }.store(in: &subscriptions)
        tab.search.dismissals.sink { [weak self] terminalTakesFocus in
            if terminalTakesFocus, self?.isActive == true {
                onFocusChange()
            }
        }.store(in: &subscriptions)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var isActive = false {
        didSet {
            tab.search.setSurfaceActive(isActive)
            status.isActive = isActive
        }
    }

    var isAwaitingClose: Bool {
        get { status.isAwaitingClose }
        set { status.isAwaitingClose = newValue }
    }

    func picture() -> NSImage? {
        terminal.picture()
    }

    override var isFlipped: Bool {
        true
    }

    override func resizeSubviews(withOldSize _: NSSize) {
        terminal.frame = bounds
        status.frame = bounds
        lockNote.place(in: bounds)
    }
}

/// The lock that just went on, for a moment, in the corner.
private final class LockNoteView: NSView {
    private static let duration: TimeInterval = 1.5

    private let badge = TabLockBadgeView(.caption)
    private let label = StyledLabel(.caption, color: .secondaryLabelColor)
    private let row = NSStackView()
    private let glass = GlassView(shape: .capsule, floatsOverContent: true)
    private var hiding: DispatchWorkItem?

    init() {
        super.init(frame: .zero)
        alphaValue = 0
        isHidden = true
        row.setViews([badge, label], in: .leading)
        row.spacing = DS.Padding.xs
        row.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: DS.Padding.m),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -DS.Padding.m),
            row.topAnchor.constraint(equalTo: content.topAnchor, constant: DS.Padding.xs),
            row.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -DS.Padding.xs),
        ])
        glass.contentView = content
        addSubview(glass)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityChildren([])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    func show(_ lock: TabLock?) {
        hiding?.cancel()
        hiding = nil
        guard let lock else {
            hide()
            return
        }
        badge.lock = lock
        label.stringValue = lock.badgeTitle
        setAccessibilityLabel(lock.badgeTitle)
        isHidden = false
        if let superview {
            place(in: superview.bounds)
        }
        DS.animate(.smooth) { self.alphaValue = 1 }
        let hiding = DispatchWorkItem { [weak self] in self?.hide() }
        self.hiding = hiding
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration, execute: hiding)
    }

    private func hide() {
        hiding = nil
        DS.animate(.smooth) {
            self.alphaValue = 0
        } completion: { [weak self] in
            // Another lock may have shown it again meanwhile.
            if let self, hiding == nil {
                isHidden = true
            }
        }
    }

    /// In the top trailing corner.
    func place(in area: NSRect) {
        guard !isHidden else { return }
        let content = row.fittingSize
        let size = NSSize(width: content.width + 2 * DS.Padding.m, height: content.height + 2 * DS.Padding.xs)
        let isRightToLeft = userInterfaceLayoutDirection == .rightToLeft
        frame = NSRect(
            x: isRightToLeft ? area.minX + DS.Padding.m : area.maxX - DS.Padding.m - size.width,
            y: area.minY + DS.Padding.m,
            width: size.width,
            height: size.height,
        )
        glass.frame = bounds
    }
}
