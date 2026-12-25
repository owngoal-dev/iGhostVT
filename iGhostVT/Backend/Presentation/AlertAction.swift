//
//  AlertAction.swift
//  iGhostVT
//

import Foundation

/// A button of a `SystemAlert` or of a card over a terminal (`TerminalStatusContent.Card`).
/// `String.LocalizationValue` keeps literals localizable; use `verbatim:` otherwise.
struct AlertAction: Identifiable {
    enum Role {
        case normal
        /// Escape presses it, and an alert that goes unanswered takes it for the answer.
        case cancel
        case destructive
    }

    let id = UUID()
    let title: String
    let role: Role
    /// Return presses it.
    let isDefault: Bool
    let handler: () -> Void

    init(
        _ title: String.LocalizationValue,
        role: Role = .normal,
        isDefault: Bool = false,
        handler: @escaping () -> Void = {},
    ) {
        self.title = String(localized: title)
        self.role = role
        self.isDefault = isDefault
        self.handler = handler
    }
}

extension [AlertAction] {
    var defaultAction: AlertAction? {
        count == 1 ? first : first(where: \.isDefault)
    }
}
