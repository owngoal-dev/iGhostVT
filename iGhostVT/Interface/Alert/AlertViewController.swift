//
//  AlertViewController.swift
//  iGhostVT
//

import SwiftUI
import UIKit

/// Modal replacement for `UIAlertController`, hosting `AlertCardView` over `AlertBackdrop`.
final class AlertViewController: OverlayPanelController {
    /// Observable text/progress for alerts updated in place while a task runs.
    final class Content: ObservableObject {
        @Published var title: String
        @Published var message: String
        @Published var progress: AlertProgress?

        init(title: String, message: String = "", progress: AlertProgress? = nil) {
            self.title = title
            self.message = message
            self.progress = progress
        }
    }

    private let content: Content
    private let actions: [AlertAction]
    private var hasAnswered = false

    /// Runs if dismissed without tapping a button (e.g. parent dismissal or window close);
    /// defaults to the last `.normal` action.
    var onDismissUnanswered: (() -> Void)?

    convenience init(
        title: String.LocalizationValue,
        message: String.LocalizationValue,
        actions: [AlertAction],
    ) {
        self.init(
            content: Content(title: String(localized: title), message: String(localized: message)),
            actions: actions,
        )
    }

    init(content: Content, actions: [AlertAction]) {
        self.content = content
        self.actions = actions
        onDismissUnanswered = actions.last { $0.kind == .normal }?.handler
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let dismissing = actions.map { action in
            AlertAction(verbatim: action.title, kind: action.kind) { [weak self] in
                self?.answer(action)
            }
        }
        install(AlertPane(content: content, actions: dismissing))
    }

    /// Dismisses without running an action; defers if mid-presentation because UIKit drops in-flight dismissals.
    func close(then completion: (() -> Void)? = nil) {
        hasAnswered = true
        if isBeingPresented, let coordinator = transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                self?.close(then: completion)
            }
            return
        }
        guard presentingViewController != nil, !isBeingDismissed else {
            completion?()
            return
        }
        dismiss(animated: true, completion: completion)
    }

    override var wantsPresentation: Bool {
        !hasAnswered
    }

    static let didDisappear = Notification.Name("wiki.qaq.ighostvt.alertDidDisappear")

    static func isShowing(in window: UIWindow) -> Bool {
        var controller = window.rootViewController?.presentedViewController
        while let current = controller {
            if current is AlertViewController, !current.isBeingDismissed {
                return true
            }
            controller = current.presentedViewController
        }
        return false
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || presentingViewController == nil else { return }
        if !hasAnswered {
            hasAnswered = true
            onDismissUnanswered?()
        }
        NotificationCenter.default.post(name: Self.didDisappear, object: self)
    }

    private func answer(_ action: AlertAction) {
        guard !hasAnswered else { return }
        hasAnswered = true
        dismiss(animated: true, completion: action.handler)
    }
}

private struct AlertPane: View {
    @ObservedObject var content: AlertViewController.Content
    let actions: [AlertAction]

    var body: some View {
        AlertBackdrop {
            AlertCardView(
                title: content.title,
                message: content.message,
                actions: actions,
                progress: content.progress,
            )
        }
    }
}
