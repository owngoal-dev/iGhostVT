//
//  AlertViewController.swift
//  iGhostVT
//

import Combine
#if targetEnvironment(macCatalyst)
    import SwiftUI
#endif
import UIKit

/// Modal replacement for `UIAlertController`: an `AlertCard` in the middle of a dimmed window.
final class AlertViewController: OverlayPanelController {
    typealias Content = AlertContent

    private let content: Content
    private let actions: [AlertAction]
    private var hasAnswered = false
    private var contentChanges: AnyCancellable?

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
        #if targetEnvironment(macCatalyst)
            install(AlertPane(content: content, actions: dismissing))
        #else
            view.backgroundColor = AlertCard.backdropColor
            let card = AlertCard(actions: dismissing)
            // Each value arrives before `content` holds it.
            contentChanges = Publishers.CombineLatest3(content.$title, content.$message, content.$progress)
                .sink { [weak card] title, message, progress in
                    card?.show(title: title, message: message, progress: progress)
                }
            view.addSubview(card)
            card.center(in: view.safeAreaLayoutGuide)
        #endif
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

    /// Alerts on their way into a window that is still clearing what was there. Often nobody else holds them, and a
    /// prompt that took the moment between two alerts for a free window would take the second one down.
    private static var waiting: [AlertViewController: UIWindow] = [:]

    override func present(in window: UIWindow?) {
        Self.waiting[self] = window
        super.present(in: window)
        guard presentingViewController != nil || !wantsPresentation || window?.rootViewController == nil else { return }
        Self.waiting[self] = nil
        if hasAnswered {
            NotificationCenter.default.post(name: Self.didDisappear, object: self)
        }
    }

    /// Counts one that is about to be shown.
    static func isShowing(in window: UIWindow) -> Bool {
        guard !waiting.values.contains(window) else { return true }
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
        leaveUnanswered()
        NotificationCenter.default.post(name: Self.didDisappear, object: self)
    }

    override func presentationDidFail() {
        AppLog.warning(.app, "an alert was not presented: the window stayed busy")
        leaveUnanswered()
    }

    private func leaveUnanswered() {
        guard !hasAnswered else { return }
        hasAnswered = true
        onDismissUnanswered?()
    }

    private func answer(_ action: AlertAction) {
        guard !hasAnswered else { return }
        hasAnswered = true
        dismiss(animated: true, completion: action.handler)
    }
}

#if targetEnvironment(macCatalyst)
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
#endif
