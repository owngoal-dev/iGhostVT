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
    private static let symbolSize: CGFloat = 28

    init(_ item: WelcomeItem) {
        super.init(frame: .zero)
        let icon = UIImageView(image: UIImage(
            systemName: item.symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        ))
        icon.contentMode = .center
        icon.widthAnchor.constraint(equalToConstant: Self.symbolSize).isActive = true
        icon.heightAnchor.constraint(equalToConstant: Self.symbolSize).isActive = true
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
        let row = UIStackView(arrangedSubviews: [icon, texts])
        row.alignment = .center
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        isAccessibilityElement = true
        accessibilityLabel = [item.title, item.detail].joined(separator: ", ")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
