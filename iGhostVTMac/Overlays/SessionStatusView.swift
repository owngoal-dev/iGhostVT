//
//  SessionStatusView.swift
//  iGhostVT
//

import AppKit
import Combine

/// Lies over one terminal and says why it cannot be used: a pill while it starts, a card once it needs an answer, a file
/// transfer. Clicks reach the terminal wherever nothing is shown.
final class SessionStatusView: NSView {
    /// Tabs behind keep theirs in place; only the card of the one in front may take the keyboard.
    var isActive = false {
        didSet { card?.claimsFirstResponder = isActive }
    }

    var isAwaitingClose = false {
        didSet {
            if isAwaitingClose != oldValue {
                update()
            }
        }
    }

    /// The dim fills the view; the card and the pills stay within these.
    var contentInsets = NSEdgeInsets() {
        didSet {
            top.constant = contentInsets.top
            left.constant = contentInsets.left
            bottom.constant = contentInsets.bottom
            right.constant = contentInsets.right
        }
    }

    private let store: TerminalSessionStore
    private let onCloseTab: () -> Void
    private var changes: AnyCancellable?
    private var isUpdateScheduled = false

    private let backdrop = StatusBackdropView()
    private var isDimmed = false
    private var card: StatusCard?
    private var cardContent: TerminalStatusContent.Card?
    private var pill: StatusPillView?
    private var transfer: TransferPillView?

    private let area = NSLayoutGuide()
    private lazy var top = area.topAnchor.constraint(equalTo: topAnchor)
    private lazy var left = area.leftAnchor.constraint(equalTo: leftAnchor)
    private lazy var bottom = bottomAnchor.constraint(equalTo: area.bottomAnchor)
    private lazy var right = rightAnchor.constraint(equalTo: area.rightAnchor)

    init(tab: TerminalTab, onCloseTab: @escaping () -> Void) {
        store = tab.store
        self.onCloseTab = onCloseTab
        super.init(frame: .zero)
        backdrop.alphaValue = 0
        backdrop.isHidden = true
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)
        addLayoutGuide(area)
        // A view not laid out yet has no room for the insets.
        for edge in [bottom, right] {
            edge.priority = .init(999)
        }
        NSLayoutConstraint.activate([top, left, bottom, right])
        changes = store.objectWillChange.merge(with: MacLaunchAgent.shared.objectWillChange)
            .sink { [weak self] in self?.updateSoon() }
        update()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self || (hit === backdrop && !isDimmed) ? nil : hit
    }

    /// The store says so before it writes, and one change of state often writes several values.
    private func updateSoon() {
        guard !isUpdateScheduled else { return }
        isUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.isUpdateScheduled = false
            self?.update()
        }
    }

    private func update() {
        var isDimmed = false
        var cardContent: TerminalStatusContent.Card?
        var pillText: (String, spins: Bool)?
        var transferInfo: ZmodemTransferInfo?
        switch TerminalStatusContent(
            store: store,
            agent: .shared,
            isAwaitingClose: isAwaitingClose,
            onCloseTab: onCloseTab,
        ) {
        case .none: break
        case .dim: isDimmed = true
        case let .pill(text): pillText = (text, true)
        case let .notice(text): pillText = (text, false)
        case let .transfer(info, waiting):
            transferInfo = info
            pillText = waiting.map { ($0, true) }
        case let .card(shown):
            isDimmed = true
            cardContent = shown
        }

        var leaving: [NSView?] = []
        var arriving: [NSView?] = []
        if !isSameCard(cardContent, self.cardContent) {
            card?.claimsFirstResponder = false
            leaving.append(card)
            card = cardContent.map(makeCard)
            arriving.append(card)
            self.cardContent = cardContent
        }
        if pill?.text != pillText?.0 || pill?.spins != pillText?.spins {
            leaving.append(pill)
            pill = pillText.map { makePill($0.0, spins: $0.spins) }
            arriving.append(pill)
        }
        if let transfer, let transferInfo {
            transfer.show(transferInfo)
        } else {
            leaving.append(transfer)
            transfer = transferInfo.map(makeTransfer)
            arriving.append(transfer)
        }
        replace(leaving.compactMap(\.self), with: arriving.compactMap(\.self), isDimmed: isDimmed)
    }

    /// The buttons act on the same tab either way, so a card that reads the same need not be built again.
    private func isSameCard(_ one: TerminalStatusContent.Card?, _ other: TerminalStatusContent.Card?) -> Bool {
        one?.title == other?.title && one?.message == other?.message
            && one?.actions.map(\.title) == other?.actions.map(\.title)
    }

    private func replace(_ leaving: [NSView], with arriving: [NSView], isDimmed: Bool) {
        guard !leaving.isEmpty || !arriving.isEmpty || isDimmed != self.isDimmed else { return }
        self.isDimmed = isDimmed
        if isDimmed {
            backdrop.isHidden = false
        }
        leaving.forEach { $0.setAccessibilityHidden(true) }
        let changes = { [backdrop] in
            backdrop.alphaValue = isDimmed ? 1 : 0
            leaving.forEach { $0.alphaValue = 0 }
            arriving.forEach { $0.alphaValue = 1 }
        }
        let finish = { [weak self] in
            leaving.forEach { $0.removeFromSuperview() }
            // Clear, it would still set the pointer over the terminal.
            if let self {
                backdrop.isHidden = !self.isDimmed
            }
        }
        // A new tab fades in whole, with its status already in place.
        guard window != nil else {
            changes()
            finish()
            return
        }
        arriving.forEach { $0.alphaValue = 0 }
        layoutSubtreeIfNeeded()
        DS.animate(.smooth, changes, completion: finish)
    }

    // MARK: - Parts

    private func makeCard(_ content: TerminalStatusContent.Card) -> StatusCard {
        let card = StatusCard(content, claimsFirstResponder: isActive)
        addSubview(card)
        center(card)
        return card
    }

    private func makePill(_ text: String, spins: Bool) -> StatusPillView {
        let pill = StatusPillView(text, spins: spins)
        addSubview(pill)
        center(pill)
        return pill
    }

    private func center(_ view: NSView) {
        let widest = view.widthAnchor.constraint(lessThanOrEqualTo: area.widthAnchor, constant: -2 * DS.Padding.l)
        widest.priority = .init(999)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: area.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: area.centerYAnchor),
            widest,
        ])
    }

    /// In the corner, out of the way.
    private func makeTransfer(_ info: ZmodemTransferInfo) -> TransferPillView {
        let transfer = TransferPillView(info) { [store] in store.cancelZmodemTransfer() }
        addSubview(transfer)
        NSLayoutConstraint.activate([
            transfer.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -DS.Padding.l),
            transfer.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -DS.Padding.l),
        ])
        return transfer
    }
}

/// Takes every click, scroll and drop meant for what it covers.
private final class StatusBackdropView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.cursorUpdate, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
        ))
        // A drag goes to the frontmost view registered for it, not the frontmost view: turned down here, it stays off
        // the terminal.
        registerForDraggedTypes(TerminalDrop.types)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The terminal underneath still follows the pointer and would show its own.
    override func cursorUpdate(with _: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseMoved(with _: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseDown(with _: NSEvent) {}
    override func mouseDragged(with _: NSEvent) {}
    override func mouseUp(with _: NSEvent) {}
    override func rightMouseDown(with _: NSEvent) {}
    override func rightMouseUp(with _: NSEvent) {}
    override func otherMouseDown(with _: NSEvent) {}
    override func otherMouseUp(with _: NSEvent) {}
    override func scrollWheel(with _: NSEvent) {}
}
