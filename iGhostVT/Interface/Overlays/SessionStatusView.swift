//
//  SessionStatusView.swift
//  iGhostVT
//

import Combine
import UIKit

/// Lies over one terminal and says why it cannot be used: a pill while it starts, a card once it needs an answer, a file
/// transfer. Touches reach the terminal wherever nothing is shown.
final class SessionStatusView: UIView {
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

    var isCompact = true {
        didSet {
            guard isCompact != oldValue else { return }
            transfer?.growsIn = isCompact
            placeTransfer()
        }
    }

    /// The dim fills the view, under the bars too; the card and the pills stay within these.
    var contentInsets = UIEdgeInsets.zero {
        didSet {
            top.constant = contentInsets.top
            left.constant = contentInsets.left
            bottom.constant = contentInsets.bottom
            right.constant = contentInsets.right
            // Set as the pane is placed: the card moves with it rather than ahead of it.
            if window != nil {
                layoutIfNeeded()
            }
        }
    }

    private let store: TerminalSessionStore
    private let onCloseTab: () -> Void
    private var changes: AnyCancellable?
    private var isUpdateScheduled = false

    private var content = TerminalStatusContent.none
    private let backdrop = UIView()
    private var card: AlertCard?
    private var pill: StatusPillView?
    private var transfer: TransferPillView?

    private let area = UILayoutGuide()
    private lazy var top = area.topAnchor.constraint(equalTo: topAnchor)
    private lazy var left = area.leftAnchor.constraint(equalTo: leftAnchor)
    private lazy var bottom = bottomAnchor.constraint(equalTo: area.bottomAnchor)
    private lazy var right = rightAnchor.constraint(equalTo: area.rightAnchor)
    private var transferPlacement: [NSLayoutConstraint] = []

    init(tab: TerminalTab, onCloseTab: @escaping () -> Void) {
        store = tab.store
        self.onCloseTab = onCloseTab
        super.init(frame: .zero)
        backdrop.backgroundColor = AlertCard.backdropColor
        backdrop.alpha = 0
        addSubview(backdrop, insets: .zero)
        addLayoutGuide(area)
        // A view not laid out yet has no room for the insets.
        bottom.priority = GlassPanelView.limit
        right.priority = GlassPanelView.limit
        NSLayoutConstraint.activate([top, left, bottom, right])
        changes = store.objectWillChange.merge(with: MacLaunchAgent.shared.objectWillChange)
            .sink { [weak self] in self?.updateSoon() }
        update()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Settings over the window took the focus from the card, and does not give it back.
    func reclaimFirstResponder() {
        card?.claimFirstResponder()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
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
        let content = TerminalStatusContent(
            store: store,
            agent: .shared,
            isAwaitingClose: isAwaitingClose,
            onCloseTab: onCloseTab,
        )
        guard content != self.content else { return }
        self.content = content

        var isDimmed = false
        var cardContent: TerminalStatusContent.Card?
        var pillText: (String, spins: Bool)?
        var transferInfo: ZmodemTransferInfo?
        switch content {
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

        var leaving: [GlassPanelView?] = []
        var arriving: [GlassPanelView?] = []
        // An equal card never gets this far.
        card?.claimsFirstResponder = false
        leaving.append(card)
        card = cardContent.map(makeCard)
        arriving.append(card)
        accessibilityViewIsModal = card != nil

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

    private func replace(_ leaving: [GlassPanelView], with arriving: [GlassPanelView], isDimmed: Bool) {
        for view in leaving {
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }
        let dim: CGFloat = isDimmed ? 1 : 0
        guard !leaving.isEmpty || !arriving.isEmpty || backdrop.alpha != dim else { return }
        let changes = { [backdrop] in
            backdrop.alpha = dim
            leaving.forEach { $0.setShown(false) }
            arriving.forEach { $0.setShown(true) }
        }
        let finish = {
            leaving.forEach { $0.removeFromSuperview() }
        }
        // A new tab fades in whole, with its status already in place.
        guard window != nil else {
            changes()
            finish()
            return
        }
        UIView.performWithoutAnimation { layoutIfNeeded() }
        DS.animate(.smooth, changes, completion: finish)
    }

    // MARK: - Parts

    private func makeCard(_ content: TerminalStatusContent.Card) -> AlertCard {
        let card = AlertCard(actions: content.actions, claimsFirstResponder: isActive)
        card.show(title: content.title, message: content.message)
        card.setShown(false)
        addSubview(card)
        card.center(in: area)
        return card
    }

    private func makePill(_ text: String, spins: Bool) -> StatusPillView {
        let pill = StatusPillView(text, spins: spins)
        pill.setShown(false)
        addSubview(pill)
        pill.center(in: area)
        return pill
    }

    private func makeTransfer(_ info: ZmodemTransferInfo) -> TransferPillView {
        let transfer = TransferPillView(info) { [store] in store.cancelZmodemTransfer() }
        transfer.growsIn = isCompact
        transfer.setShown(false)
        addSubview(transfer)
        transfer.stay(inside: area)
        self.transfer = transfer
        placeTransfer()
        return transfer
    }

    /// At the bottom, over the key bar's middle on a phone and out of the way in the corner elsewhere.
    private func placeTransfer() {
        guard let transfer else { return }
        NSLayoutConstraint.deactivate(transferPlacement)
        transferPlacement = [
            transfer.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -DS.Padding.l),
            isCompact
                ? transfer.centerXAnchor.constraint(equalTo: area.centerXAnchor)
                : transfer.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -DS.Padding.l),
        ]
        NSLayoutConstraint.activate(transferPlacement)
    }
}
