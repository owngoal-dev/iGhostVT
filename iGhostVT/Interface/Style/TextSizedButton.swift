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
