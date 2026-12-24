//
//  LockHintView.swift
//  iGhostVT
//

import UIKit

/// Says for a moment which of the two locks a tab has: when it is set, and when a touch meets it.
final class LockHintView: UIVisualEffectView {
    private static let stay: TimeInterval = 1.5

    private let badge = TabLockBadgeView(.caption)
    private let title = StyledLabel(.caption, color: .secondaryLabel)
    private var showing = 0

    init() {
        super.init(effect: UIBlurEffect(style: .systemThinMaterial))
        isUserInteractionEnabled = false
        isHidden = true
        alpha = 0
        clipsToBounds = true
        layer.cornerCurve = .continuous
        isAccessibilityElement = true

        let stack = UIStackView(arrangedSubviews: [badge, title])
        stack.alignment = .center
        stack.spacing = DS.Padding.xs
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: DS.Padding.xs),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -DS.Padding.xs),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: DS.Padding.m),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -DS.Padding.m),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    /// Nil takes the hint away at once: the tab was unlocked.
    func announce(_ lock: TabLock?) {
        showing += 1
        guard let lock else { return fade(in: false) }
        badge.lock = lock
        title.text = lock.badgeTitle
        accessibilityLabel = lock.badgeTitle
        fade(in: true)
        let current = showing
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stay) { [weak self] in
            guard let self, showing == current else { return }
            fade(in: false)
        }
    }

    private func fade(in isShown: Bool) {
        if isShown {
            isHidden = false
        }
        DS.animate(.smooth) {
            self.alpha = isShown ? 1 : 0
        } completion: { [weak self] in
            guard let self, alpha == 0 else { return }
            isHidden = true
        }
    }
}
