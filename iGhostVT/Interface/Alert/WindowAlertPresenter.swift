//
//  WindowAlertPresenter.swift
//  iGhostVT
//

import Combine
import SwiftUI
import UIKit

/// Presents model-driven requests as one `SystemAlert` on the window's front-most context.
/// Every alert action must invoke `finish` to clear the presentation slot and trigger `onFinish`.
@MainActor
struct WindowAlertPresenter<Request, Requests: Publisher>: ViewModifier
    where Requests.Output == Request?, Requests.Failure == Never
{
    let requests: Requests
    var onFinish: @MainActor () -> Void = {}
    let makeAlert: @MainActor (Request, _ finish: @escaping () -> Void) -> SystemAlert

    @State private var window: UIWindow?
    @State private var pending: Request?
    @State private var presented: SystemAlert?

    func body(content: Content) -> some View {
        content
            .background(WindowReader(window: $window))
            .onReceive(requests) { request in
                pending = request
                if request == nil {
                    // Settled without an answer: the tab it was about is gone.
                    presented?.close()
                    presented = nil
                }
                present()
            }
            // Retry once the window arrives if a request fired before WindowReader attached.
            .onChange(of: window == nil) { _ in present() }
    }

    private func present() {
        guard let request = pending, let window, presented == nil else { return }
        let alert = makeAlert(request) {
            presented = nil
            pending = nil
            onFinish()
        }
        presented = alert
        alert.present(in: window)
    }
}

extension WindowAlertPresenter where Request == Void {
    init<Triggers: Publisher>(
        when triggers: Triggers,
        onFinish: @escaping @MainActor () -> Void = {},
        makeAlert: @escaping @MainActor (_ finish: @escaping () -> Void) -> SystemAlert,
    ) where Requests == Publishers.Map<Triggers, Void?>, Triggers.Output == Bool, Triggers.Failure == Never {
        self.init(
            requests: triggers.map { $0 ? () : nil },
            onFinish: onFinish,
            makeAlert: { _, finish in makeAlert(finish) },
        )
    }
}
