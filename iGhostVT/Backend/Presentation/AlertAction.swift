//
//  AlertAction.swift
//  iGhostVT
//

import Combine
import Foundation

/// One alert action. `String.LocalizationValue` keeps literals localizable; use `verbatim:` otherwise.
struct AlertAction: Identifiable {
    enum Kind {
        case normal
        case highlighted
        /// Filled styling without becoming Return's default action.
        case filled
    }

    let id = UUID()
    let title: String
    let kind: Kind
    /// Closes a tab. On iOS it runs before the alert starts to go: UIKit then gives the keyboard back to whoever had it,
    /// which must not be the terminal about to close.
    let closesTab: Bool
    let handler: () -> Void

    init(
        _ title: String.LocalizationValue,
        kind: Kind = .normal,
        closesTab: Bool = false,
        handler: @escaping () -> Void = {},
    ) {
        self.init(verbatim: String(localized: title), kind: kind, closesTab: closesTab, handler: handler)
    }

    init(
        verbatim title: String,
        kind: Kind = .normal,
        closesTab: Bool = false,
        handler: @escaping () -> Void = {},
    ) {
        self.title = title
        self.kind = kind
        self.closesTab = closesTab
        self.handler = handler
    }
}

extension [AlertAction] {
    var defaultAction: AlertAction? {
        if count == 1 {
            return first
        }
        return first { $0.kind == .highlighted }
    }
}

enum AlertProgress: Equatable {
    case indeterminate
    case fraction(Double)
}

/// Observable text/progress for alerts updated in place while a task runs.
final class AlertContent: ObservableObject {
    @Published var title: String
    @Published var message: String
    @Published var progress: AlertProgress?

    init(title: String, message: String = "", progress: AlertProgress? = nil) {
        self.title = title
        self.message = message
        self.progress = progress
    }
}
