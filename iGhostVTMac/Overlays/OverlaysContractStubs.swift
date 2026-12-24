//
//  OverlaysContractStubs.swift
//  iGhostVT
//

import AppKit

// The least that lets everything calling these compile. mac-settings replaces this file with the real ones.

final class AlertViewController: NSViewController {
    typealias Content = AlertContent

    static let didDisappear = Notification.Name("AlertViewController.didDisappear")
    var onDismissUnanswered: (() -> Void)?

    convenience init(title: String.LocalizationValue, message: String.LocalizationValue, actions: [AlertAction]) {
        self.init(
            content: AlertContent(title: String(localized: title), message: String(localized: message)),
            actions: actions,
        )
    }

    init(content _: AlertContent, actions _: [AlertAction]) {
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func isShowing(in _: PlatformWindow) -> Bool {
        false
    }

    func present(in _: PlatformWindow?) {}

    func close(then completion: (() -> Void)? = nil) {
        completion?()
    }
}

final class SessionStatusView: NSView {
    var isActive = false
    var isAwaitingClose = false
    var contentInsets = NSEdgeInsets()

    init(tab _: TerminalTab, onCloseTab _: @escaping () -> Void) {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
enum ShareSheet {
    static func present(_: URL, in _: PlatformWindow?) {}
}

@MainActor
enum CopiedIndicator {
    static func present(in _: PlatformWindow?) {}
}
