//
//  WelcomeItemView.swift
//  iGhostVT
//

import UIKit

/// One thing a page of the welcome has to say.
struct WelcomeItem {
    let symbol: String
    let title: String
    let detail: String
}

final class WelcomeItemView: UIView {
    private static let symbolSize: CGFloat = 17
    /// The symbols grow with the accessibility sizes up to this. A larger one would take the room of the text.
    private static let largestSymbolSize: CGFloat = 30
    private static let iconSize: CGFloat = 28

    private let symbol: String
    private let icon = UIImageView()
    private let row = UIStackView()
    private lazy var iconWidth = icon.widthAnchor.constraint(equalToConstant: Self.iconSize)
    private lazy var iconHeight = icon.heightAnchor.constraint(equalToConstant: Self.iconSize)

    init(_ item: WelcomeItem) {
        symbol = item.symbol
        super.init(frame: .zero)
        icon.contentMode = .center
        let title = StyledLabel(.labelEmphasis)
        title.text = item.title
        let detail = StyledLabel(.detail, color: .secondaryLabel)
        detail.text = item.detail
        for label in [title, detail] {
            label.numberOfLines = 0
        }
        let texts = UIStackView(arrangedSubviews: [title, detail])
        texts.axis = .vertical
        texts.spacing = 2
        row.addArrangedSubview(icon)
        row.addArrangedSubview(texts)
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            iconWidth,
            iconHeight,
            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        isAccessibilityElement = true
        accessibilityLabel = [item.title, item.detail].joined(separator: ", ")
        showIcon()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            showIcon()
        }
    }

    /// Beside the middle of the texts, or beside the first line of the title where they run over many lines.
    private func showIcon() {
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let scaled = UIFontMetrics(forTextStyle: .body).scaledValue(for: Self.symbolSize, compatibleWith: traitCollection)
        let size = isLarge ? min(scaled, Self.largestSymbolSize) : Self.symbolSize
        icon.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium)
        )
        iconWidth.constant = Self.iconSize * size / Self.symbolSize
        iconHeight.constant = isLarge ? DS.font(.labelEmphasis).lineHeight : Self.iconSize
        row.alignment = isLarge ? .top : .center
    }
}
