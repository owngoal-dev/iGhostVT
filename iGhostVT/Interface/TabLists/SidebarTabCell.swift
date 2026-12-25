//
//  SidebarTabCell.swift
//  iGhostVT
//

import Combine
import UIKit

/// One tab in the sidebar: a rounded plate with its name, and × or the lock behind it.
final class SidebarTabCell: UITableViewCell {
    /// A phone's rows close and lock by swiping and show no ×.
    static let closesBySwipe = UIDevice.current.userInterfaceIdiom == .phone

    private static let slotSide = TabListCloseButton.side
    private static let slotSpacing = DS.Padding.xl

    static var height: CGFloat {
        TabNameStack.height(.labelEmphasis, spacing: 2) + 2 * DS.Padding.s + SidebarLayout.rowSpacing
    }

    var onClose: (() -> Void)?
    var onMiddleClick: (() -> Void)?

    private let plate = UIView()
    private let names = TabNameStack(.label, spacing: 2)
    private let lockBadge = TabLockBadgeView()
    private lazy var closeButton = TabListCloseButton { [weak self] in self?.onClose?() }
    private lazy var namesEnd = names.trailingAnchor.constraint(equalTo: plate.trailingAnchor)
    private var lock: TabLock?
    private var lockObservation: AnyCancellable?

    var isActive = false {
        didSet {
            names.title.role = isActive ? .labelEmphasis : .label
            plate.backgroundColor = isActive ? .selectionFill : .clear
        }
    }

    override init(style: CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        automaticallyUpdatesBackgroundConfiguration = false
        backgroundConfiguration = .clear()
        isAccessibilityElement = true

        plate.layer.cornerRadius = DS.Radius.m
        plate.layer.cornerCurve = .continuous
        contentView.fill(with: plate, insets: NSDirectionalEdgeInsets(
            top: SidebarLayout.rowSpacing / 2,
            leading: DS.Padding.m,
            bottom: SidebarLayout.rowSpacing / 2,
            trailing: DS.Padding.m,
        ))
        lockBadge.contentMode = .center
        for view in [names, lockBadge, closeButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            plate.addSubview(view)
        }
        NSLayoutConstraint.activate([
            names.leadingAnchor.constraint(equalTo: plate.leadingAnchor, constant: DS.Padding.m),
            names.centerYAnchor.constraint(equalTo: plate.centerYAnchor),
            namesEnd,
            closeButton.trailingAnchor.constraint(equalTo: plate.trailingAnchor, constant: -DS.Padding.m),
            closeButton.centerYAnchor.constraint(equalTo: plate.centerYAnchor),
            lockBadge.centerXAnchor.constraint(equalTo: closeButton.centerXAnchor),
            lockBadge.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
        ])
        addGestureRecognizer(MiddleClickGesture { [weak self] in self?.onMiddleClick?() })
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// A retitle changes only the labels, which follow the tab themselves: reloading the row would end a swipe on it.
    func show(_ tab: TerminalTab, isActive: Bool) {
        names.tab = tab
        self.isActive = isActive
        showTheme()
        lockObservation = tab.attributes.$lock.sink { [weak self] in self?.showLock($0) }
    }

    func showTheme() {
        plate.followThemeLook(traitCollection)
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) {
            showTheme()
        }
    }

    private func showLock(_ lock: TabLock?) {
        self.lock = lock
        lockBadge.lock = lock
        closeButton.isHidden = Self.closesBySwipe || lock != nil
        namesEnd.constant = lock == nil && closeButton.isHidden
            ? -(DS.Padding.m + 2 * DS.Padding.s)
            : -(DS.Padding.m + Self.slotSide + Self.slotSpacing)
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        plate.alpha = highlighted ? 0.7 : 1
    }

    /// The plate alone, on the sidebar's own color, for a lifted row.
    func previewParameters() -> UIDragPreviewParameters {
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = AppTheme.shared.backgroundColor
        parameters.visiblePath = UIBezierPath(
            roundedRect: plate.convert(plate.bounds, to: self),
            cornerRadius: DS.Radius.m,
        )
        return parameters
    }

    // MARK: - Accessibility

    override var accessibilityLabel: String? {
        get { [names.spokenText, lock?.badgeTitle].compactMap(\.self).joined(separator: ", ") }
        set {}
    }

    override var accessibilityValue: String? {
        get { names.title.accessibilityValue }
        set {}
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get { isActive ? [.button, .selected] : .button }
        set {}
    }

    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(plate.bounds, in: plate) }
        set {}
    }

    /// On a phone the table offers its swipes here by itself.
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            guard !closeButton.isHidden else { return super.accessibilityCustomActions }
            return [UIAccessibilityCustomAction(name: String(localized: "Close Tab")) { [weak self] _ in
                self?.onClose?()
                return true
            }]
        }
        set { super.accessibilityCustomActions = newValue }
    }
}
