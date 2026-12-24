//
//  OverlayPanelController.swift
//  iGhostVT
//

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

    /// UIKit kept refusing for two seconds: nobody will see this.
    func presentationDidFail() {}

    private var refusals = 0

    /// Presents on the window's front-most context, waiting on in-flight transitions so UIKit doesn't drop it.
    func present(in window: UIWindow?) {
        // A try can be taken late. The next one would find this very alert in front, and dismiss it to make room.
        guard wantsPresentation, presentingViewController == nil, var presenter = window?.rootViewController else { return }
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
                // UIKit drops a dismissal while that one is still coming up.
                if presented.isBeingPresented, let coordinator = presented.transitionCoordinator {
                    coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                        self?.present(in: window)
                    }
                    return
                }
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
        refusals += 1
        guard refusals < 20 else { return presentationDidFail() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.present(in: window)
        }
    }
}
