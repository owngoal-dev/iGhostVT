//
//  StyledLabel.swift
//  iGhostVT
//

import UIKit

/// A label in one of the design system's text roles, at the size the system asks for now.
class StyledLabel: UILabel {
    var role: DS.TextRole {
        didSet { font = DS.font(role) }
    }

    init(_ role: DS.TextRole, color: UIColor = .label) {
        self.role = role
        super.init(frame: .zero)
        font = DS.font(role)
        textColor = color
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            font = DS.font(role)
        }
    }
}
