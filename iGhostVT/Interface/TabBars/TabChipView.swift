//
//  TabChipView.swift
//  iGhostVT
//

import Combine
import UIKit

/// One tab in a strip: a capsule in the top strip's row, a cell in the side strip's column. The labels follow the tab
/// by themselves, and nothing here is sized by their text, so a retitle moves neither this chip nor the next.
final class TabChipView: UIView {
    static let cellSize = CGSize(width: 68, height: 60)
    private static let closeSide: CGFloat = 20
    private static let liftedScale: CGFloat = 1.04

    let tab: TerminalTab
    private let axis: NSLayoutConstraint.Axis
    private let face = LabelGroupView()
    private let fill = UIView()
    private let title: TabTitleLabel
    private let badge = TabLockBadgeView()
    private let closeButton = UIButton(configuration: .plain())
    private let closeIcon = UIImageView()
    private var platter: UIView?
    private var lockChanges: AnyCancellable?

    init(tab: TerminalTab, in tabManager: TabManager, axis: NSLayoutConstraint.Axis) {
        self.tab = tab
        self.axis = axis
        title = TabTitleLabel(axis == .horizontal ? .label : .caption)
        super.init(frame: .zero)

        title.tab = tab
        title.numberOfLines = axis == .horizontal ? 1 : 2
        face.labels = [title, badge]
        face.onActivate = { [weak tab, weak tabManager] in
            guard let tab else { return }
            tabManager?.activate(tab)
        }
        fill.backgroundColor = .selectionFill
        fill.isHidden = true

        closeIcon.tintColor = .secondaryLabel
        closeIcon.contentMode = .center
        closeIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)
            .applying(UIImage.SymbolConfiguration(weight: .semibold))
        closeIcon.image = UIImage(systemName: trailingSymbol)
        closeButton.isAccessibilityElement = true
        closeButton.accessibilityLabel = String(localized: "Close Tab")
        closeButton.addSubview(closeIcon)
        closeButton.configurationUpdateHandler = { [weak closeIcon] button in
            closeIcon?.alpha = button.isHighlighted ? 0.5 : 1
        }
        closeButton.addAction(UIAction { [weak tab, weak tabManager] _ in
            guard let tab else { return }
            tabManager?.requestClose(tab, from: .closeButton)
        }, for: .touchUpInside)

        addSubview(fill)
        addSubview(face)
        face.addSubview(title)
        face.addSubview(badge)
        addSubview(closeButton)
        addGestureRecognizer(MiddleClickGesture { [weak tab, weak tabManager] in
            guard let tab else { return }
            tabManager?.requestClose(tab, from: .middleClick)
        })
        lockChanges = tab.attributes.$lock.sink { [weak self] lock in
            self?.badge.lock = lock
            self?.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// A lone tab is active too, but filling its chip would make it look like a button on its own.
    func setActive(_ isActive: Bool, isAlone: Bool) {
        face.accessibilityTraits = isActive ? [.button, .selected] : .button
        fill.isHidden = !isActive || isAlone
    }

    /// Does what a tap there does, for a touch the button and the strip's own tap did not get.
    func tap(at point: CGPoint) {
        if closeButton.frame.contains(point) {
            closeButton.sendActions(for: .touchUpInside)
        } else {
            face.onActivate?()
        }
    }

    /// What letting go would do while the chip is carried, nil while it rests. Set it inside an animation.
    var outcome: TabDragRules.Outcome? {
        didSet {
            guard outcome != oldValue else { return }
            if outcome != nil, oldValue == nil {
                UIView.performWithoutAnimation { preparePlatter() }
            }
            platter?.alpha = outcome == nil ? 0 : 1
            transform = outcome == nil
                ? .identity
                : CGAffineTransform(scaleX: Self.liftedScale, y: Self.liftedScale)
            showTrailingSymbol()
        }
    }

    private var trailingSymbol: String {
        switch outcome {
        case .newWindow: "arrow.up.right"
        case .joinWindow: "arrow.down.left"
        case .stay, .reorder, nil: "xmark"
        }
    }

    private var shownSymbol = "xmark"

    private func showTrailingSymbol() {
        guard shownSymbol != trailingSymbol else { return }
        shownSymbol = trailingSymbol
        guard let image = UIImage(systemName: trailingSymbol) else { return }
        if #available(iOS 17.0, *) {
            closeIcon.setSymbolImage(image, contentTransition: .replace)
        } else {
            UIView.transition(with: closeIcon, duration: 0.2, options: .transitionCrossDissolve) {
                self.closeIcon.image = image
            }
        }
    }

    /// Opaque, so the chips a carried one passes over do not show through it.
    private func preparePlatter() {
        let platter = platter ?? {
            let platter = UIView()
            platter.alpha = 0
            platter.layer.shadowOpacity = 0.22
            platter.layer.shadowRadius = 6
            platter.layer.shadowOffset = CGSize(width: 0, height: 2)
            let tint = UIView()
            tint.backgroundColor = .label.withAlphaComponent(0.08)
            platter.addSubview(tint)
            insertSubview(platter, at: 0)
            self.platter = platter
            return platter
        }()
        platter.backgroundColor = AppTheme.shared.backgroundColor
        layoutPlatter()
    }

    private func layoutPlatter() {
        guard let platter else { return }
        platter.frame = bounds
        platter.subviews.first?.frame = bounds
        for view in [platter] + platter.subviews {
            view.layer.cornerCurve = .continuous
            view.layer.cornerRadius = cornerRadius
        }
        platter.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath
    }

    private var cornerRadius: CGFloat {
        axis == .horizontal ? bounds.height / 2 : DS.Radius.m
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        // The padlock's size follows the text size.
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        face.frame = bounds
        fill.frame = bounds
        fill.layer.cornerCurve = .continuous
        fill.layer.cornerRadius = cornerRadius
        layoutPlatter()

        let close = Self.closeSide
        let lock = badge.lock == nil ? CGSize.zero : badge.intrinsicContentSize
        // Not `insetBy`: a strip that was never on screen has no size, and that would put the labels at infinity.
        func inner(dx: CGFloat, dy: CGFloat) -> CGRect {
            CGRect(x: dx, y: dy, width: max(0, bounds.width - dx * 2), height: max(0, bounds.height - dy * 2))
        }
        if axis == .horizontal {
            let inner = inner(dx: DS.Padding.m, dy: 0)
            var end = inner.maxX - close
            TabBars.place(
                closeButton,
                at: CGRect(x: end, y: bounds.midY - close / 2, width: close, height: close),
                in: bounds,
            )
            if lock.width > 0 {
                end -= DS.Padding.xs + lock.width
                let origin = CGPoint(x: end, y: bounds.midY - lock.height / 2)
                TabBars.place(badge, at: CGRect(origin: origin, size: lock), in: bounds)
            }
            let width = max(0, end - DS.Padding.xs - inner.minX)
            TabBars.place(title, at: CGRect(x: inner.minX, y: 0, width: width, height: bounds.height), in: bounds)
        } else {
            let inner = inner(dx: DS.Padding.s, dy: DS.Padding.xs)
            let row = CGRect(x: inner.minX, y: inner.maxY - close, width: inner.width, height: close)
            TabBars.place(
                closeButton,
                at: CGRect(x: bounds.maxX - DS.Padding.xs - close, y: row.minY, width: close, height: close),
                in: bounds,
            )
            let origin = CGPoint(x: row.minX, y: row.midY - lock.height / 2)
            TabBars.place(badge, at: CGRect(origin: origin, size: lock), in: bounds)
            TabBars.place(
                title,
                at: CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: row.minY - inner.minY),
                in: bounds,
            )
        }
        closeIcon.frame = closeButton.bounds
    }
}
