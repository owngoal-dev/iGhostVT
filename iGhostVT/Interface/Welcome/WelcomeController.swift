//
//  WelcomeController.swift
//  iGhostVT
//

import UIKit

/// The welcome of a first launch, in a sheet: what the app does, the default shell where there are shells, the license.
final class WelcomeController: UINavigationController {
    /// High enough for the first page in every language. On its side an iPad may give less.
    private static let sheetSize = CGSize(width: 520, height: 680)
    private let onClose: () -> Void
    #if !GHOST_REMOTE
        private let shells = WelcomeShells()
    #endif

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        isModalInPresentation = true
        viewControllers = [WelcomeFeaturesController { [weak self] in self?.showSecondPage() }]
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// A navigation controller would add the height of its bar.
    override var preferredContentSize: CGSize {
        get { Self.sheetSize }
        set {}
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        #if !GHOST_REMOTE
            shells.ask()
        #endif
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            onClose()
        }
    }

    private func showSecondPage() {
        #if GHOST_REMOTE
            showLastPage()
        #else
            show(WelcomeShellController(shells: shells) { [weak self] in self?.showLastPage() })
        #endif
    }

    private func showLastPage() {
        show(WelcomeNoticeController { [weak self] in self?.finish() })
    }

    /// The button of a page on its way out can still be pressed.
    private func show(_ page: UIViewController) {
        guard transitionCoordinator == nil else { return }
        pushViewController(page, animated: true)
    }

    private func finish() {
        guard !isBeingDismissed else { return }
        #if !GHOST_REMOTE
            shells.save()
        #endif
        #if !targetEnvironment(macCatalyst)
            // The first shell starts as the sheet leaves.
            Welcome.finish()
        #endif
        presentingViewController?.dismiss(animated: true)
    }
}
