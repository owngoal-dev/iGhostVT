//
//  WelcomeCardView.swift
//  iGhostVT
//

import UIKit

/// Rows to press, on a card with a line between each two.
final class WelcomeCardView: UIView {
    init(_ rows: [WelcomeCardRow]) {
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = DS.Radius.l
        layer.cornerCurve = .continuous
        clipsToBounds = true
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        for row in rows.dropFirst() {
            row.showsRule = true
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class WelcomeCardRow: UIControl {
    private static let minimumHeight: CGFloat = 52
    private let mark = UIImageView()
    private let rule = UIView()

    /// `mark`: the symbol at the end of the row.
    init(
        title: String,
        details: [String] = [],
        mark symbol: String,
        markColor: UIColor? = nil,
        onPress: @escaping () -> Void
    ) {
        super.init(frame: .zero)
        let titleLabel = StyledLabel(.body)
        titleLabel.text = title
        let labels = [titleLabel] + details.map { detail in
            let label = StyledLabel(.detail, color: .secondaryLabel)
            // The codes of a prompt, “\h:\w”, stay on one line.
            let text = detail.replacingOccurrences(of: ":\\", with: ":\u{2060}\\")
            // A path reads from the left in Arabic too, its first slash included.
            label.text = text.hasPrefix("/") ? "\u{200E}" + text : text
            return label
        }
        for label in labels {
            label.numberOfLines = 0
        }
        let texts = UIStackView(arrangedSubviews: labels)
        texts.axis = .vertical
        texts.spacing = 2
        mark.image = UIImage(systemName: symbol)
        mark.tintColor = markColor
        mark.preferredSymbolConfiguration = DS.symbolConfiguration(.controlEmphasis)
        mark.setContentHuggingPriority(.required, for: .horizontal)
        mark.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [texts, mark])
        row.alignment = .center
        row.spacing = DS.Padding.m
        row.isUserInteractionEnabled = false
        rule.backgroundColor = .separator
        rule.isHidden = true
        for view in [row, rule] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumHeight),
            row.topAnchor.constraint(equalTo: topAnchor, constant: DS.Padding.m),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DS.Padding.l),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DS.Padding.m),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DS.Padding.l),
            rule.topAnchor.constraint(equalTo: topAnchor),
            rule.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        isAccessibilityElement = true
        accessibilityLabel = ([title] + details).joined(separator: ", ")
        accessibilityTraits = .button
        addAction(UIAction { _ in onPress() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var showsRule: Bool {
        get { !rule.isHidden }
        set { rule.isHidden = !newValue }
    }

    /// For a row that is one of several to choose from: the mark is there only while it is the chosen one.
    override var isSelected: Bool {
        didSet {
            mark.alpha = isSelected ? 1 : 0
            accessibilityTraits = isSelected ? [.button, .selected] : .button
        }
    }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? .systemFill : nil }
    }
}
