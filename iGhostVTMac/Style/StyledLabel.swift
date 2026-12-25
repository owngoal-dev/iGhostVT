//
//  StyledLabel.swift
//  iGhostVT
//

import AppKit
import Combine

/// A label in one of the design system's text roles, at the size chosen in Settings now. One line until told otherwise.
class StyledLabel: NSTextField {
    var role: DS.TextRole {
        didSet { font = DS.font(role) }
    }

    private var textSize: AnyCancellable?

    init(_ role: DS.TextRole, color: NSColor = .labelColor) {
        self.role = role
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBezeled = false
        drawsBackground = false
        lineBreakMode = .byTruncatingTail
        // Without a coder it starts out on the left in every language.
        alignment = .natural
        font = DS.font(role)
        textColor = color
        textSize = DS.textSizeDidChange.sink { [weak self] in
            guard let self else { return }
            font = DS.font(self.role)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
