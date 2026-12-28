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

    private var isSettlePending = false
    private var settledSize: CGSize = .zero

    init(symbol: String, label: String, side: CGFloat = 44, hasGlass: Bool = true) {
        self.symbol = symbol
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: side, height: side)))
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
        configuration.preferredSymbolConfigurationForImage = DS.symbolConfiguration(.control)
        return configuration
    }

    override func updateConfiguration() {
        super.updateConfiguration()
        configuration?.baseForegroundColor = .label.withAlphaComponent(isHighlighted ? 0.5 : 1)
    }

    /// Before iOS 26, a configured button whose size changed and that is next laid out inside an animation leaves its
    /// background and symbol at the old size in the top-left corner until laid out again outside one — even inside a
    /// nested `performWithoutAnimation`. Lay it out once more on the next turn of the run loop, after any open
    /// animation block has closed.
    override func layoutSubviews() {
        super.layoutSubviews()
        if #available(iOS 26.0, *) { return }
        guard window != nil, !isHidden, bounds.size != .zero, !isSettlePending else { return }
        guard UIView.inheritedAnimationDuration > 0 || bounds.size != settledSize else { return }
        isSettlePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isSettlePending = false
            guard window != nil, !isHidden else { return }
            settledSize = bounds.size
            UIView.performWithoutAnimation {
                self.setNeedsLayout()
                self.layoutIfNeeded()
            }
        }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            configuration?.preferredSymbolConfigurationForImage = DS.symbolConfiguration(.control)
        }
    }
}
