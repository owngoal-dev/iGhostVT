//
//  TextSizedButton.swift
//  iGhostVT
//

import UIKit

/// A button whose configuration takes its fonts from `DS`, again at every text size.
class TextSizedButton: UIButton {
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.preferredContentSizeCategory != previous?.preferredContentSizeCategory {
            setNeedsUpdateConfiguration()
            // Auto Layout would go on with the old size.
            invalidateIntrinsicContentSize()
        }
    }
}

extension TextSizedButton {
    /// The one main button of a page, as wide as its column.
    static func proceed(_ title: String, action: @escaping () -> Void) -> TextSizedButton {
        var configuration = UIButton.Configuration.filled()
        configuration.title = title
        configuration.buttonSize = .large
        configuration.cornerStyle = .capsule
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = DS.font(.controlEmphasis)
            return attributes
        }
        return TextSizedButton(configuration: configuration, primaryAction: UIAction { _ in action() })
    }
}
