//
//  OverlayPanelController.swift
//  iGhostVT
//

import SwiftUI
import UIKit

/// Covers the window using `.overFullScreen` + `.crossDissolve` so underlying views never relayout or flash.
class OverlayPanelController: UIViewController {
    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    /// Overridden to cancel presentation if closed while waiting on an in-flight transition.
    var wantsPresentation: Bool {
        true
    }

    /// The window stayed busy for the whole of `presentLimit`: nobody will see this.
    func presentationDidFail() {}

    private static let presentLimit: TimeInterval = 2

    func install(_ pane: some View) {
        let host = UIHostingController(rootView: pane.interfaceTextSize().interfaceAccent().interfaceAppearance())
        host.view.backgroundColor = .clear
        addChild(host)
        view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
    }

    /// Presents on the window's front-most context, waiting on in-flight transitions so UIKit doesn't drop it.
    func present(in window: UIWindow?) {
        present(in: window, until: Date(timeIntervalSinceNow: Self.presentLimit))
    }

    private func present(in window: UIWindow?, until deadline: Date) {
        guard wantsPresentation, var presenter = window?.rootViewController else { return }
        while let presented = presenter.presentedViewController {
            guard !presented.isBeingDismissed else {
                if let coordinator = presented.transitionCoordinator {
                    coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                        self?.present(in: window)
                    }
                    return
                }
                break
            }
            // Never stack alerts: dismiss the active one first so its unanswered handler runs.
            if self is AlertViewController, presented is AlertViewController {
                presented.dismiss(animated: true) { [weak self] in
                    self?.present(in: window)
                }
                return
            }
            presenter = presented
        }
        if presenter.isBeingPresented, let coordinator = presenter.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                self?.present(in: window)
            }
            return
        }
        presenter.present(self, animated: true)
        // UIKit refuses without a word: a menu still closing, a window that has yet to come up.
        guard presentingViewController == nil else { return }
        guard Date() < deadline else { return presentationDidFail() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
            present(in: window, until: deadline)
        }
    }
}
