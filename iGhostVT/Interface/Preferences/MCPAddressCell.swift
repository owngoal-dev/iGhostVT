//
//  MCPAddressCell.swift
//  iGhostVT
//

import UIKit

/// An address that copies itself when tapped and can still be selected by hand.
final class MCPAddressCell: UITableViewCell {
    private let copyAddress: () -> Void
    private let text = UITextView()

    init(address: String, copy: @escaping () -> Void) {
        copyAddress = copy
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none
        isAccessibilityElement = true
        accessibilityLabel = address
        accessibilityHint = String(localized: "Copy Address")
        accessibilityTraits = .button

        text.text = address
        text.font = DS.font(.code)
        text.textColor = .secondaryLabel
        text.backgroundColor = .clear
        text.isEditable = false
        text.isScrollEnabled = false
        text.textContainer.lineFragmentPadding = 0
        text.textContainer.maximumNumberOfLines = 1
        text.textContainer.lineBreakMode = .byTruncatingMiddle
        text.textContainerInset = UIEdgeInsets(
            top: SettingsCell.verticalMargin + 2,
            left: 0,
            bottom: SettingsCell.verticalMargin + 2,
            right: 0
        )
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        text.addGestureRecognizer(tap)
        text.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(text)
        let margins = contentView.layoutMarginsGuide
        let bottom = text.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottom.priority = .required - 1
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: contentView.topAnchor),
            text.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            text.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            bottom,
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            text.font = DS.font(.code)
        }
    }

    /// The text view has taps of its own, for the selection.
    override func gestureRecognizer(
        _ gesture: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
    ) -> Bool {
        gesture.view is UITextView
    }

    @objc private func tapped() {
        copyAddress()
    }

    override func accessibilityActivate() -> Bool {
        copyAddress()
        return true
    }
}
