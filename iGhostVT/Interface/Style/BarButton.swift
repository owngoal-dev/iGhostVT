//
//  BarButton.swift
//  iGhostVT
//

import UIKit

/// A bar's symbol button: a circle of glass, or the bare symbol.
final class BarButton: UIButton {
    var symbol: String {
        didSet { configuration?.image = UIImage(systemName: symbol) }
    }

    init(symbol: String, label: String, side: CGFloat = 44, hasGlass: Bool = true) {
        self.symbol = symbol
        super.init(frame: .zero)
        configuration = Self.configuration(hasGlass: hasGlass)
        configuration?.image = UIImage(systemName: symbol)
        accessibilityLabel = label
        isAccessibilityElement = true
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: side),
            heightAnchor.constraint(equalToConstant: side),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func configuration(hasGlass: Bool) -> UIButton.Configuration {
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *), hasGlass {
            configuration = .glass()
        } else {
            configuration = .plain()
            if hasGlass {
                configuration.background.visualEffect = UIBlurEffect(style: .systemUltraThinMaterial)
            }
        }
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .zero
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: DS.font(.control))
        return configuration
    }

    override func updateConfiguration() {
        super.updateConfiguration()
        configuration?.baseForegroundColor = .label.withAlphaComponent(isHighlighted ? 0.5 : 1)
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: DS.font(.control))
        }
    }
}
