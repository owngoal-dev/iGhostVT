//
//  SettingsController.swift
//  iGhostVT
//

import Combine
import UIKit

/// The settings sheet on iPhone and iPad. Also the one place that asks about an opened relay file
/// (`RelayImport.pending`), however deep the page on screen is.
final class SettingsController: UINavigationController {
    private let onDismiss: () -> Void
    private var subscriptions: Set<AnyCancellable> = []
    private var relayRequest: RelayImport.Request?
    private var relayQuestion: SystemAlert?

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
        let home = SettingsHomeController()
        let close = UIButton(type: .close, primaryAction: UIAction { [weak self] _ in
            self?.presentingViewController?.dismiss(animated: true)
        })
        home.navigationItem.rightBarButtonItem = UIBarButtonItem(customView: close)
        viewControllers = [home]
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Both hold the last value: a request made before the sheet was up still counts.
        SettingsRequest.pending
            .sink { [weak self] page in
                guard let page else { return }
                SettingsRequest.pending.send(nil)
                switch page {
                case .remoteAccess: self?.showRemoteAccess()
                case .font: self?.showFonts()
                }
            }
            .store(in: &subscriptions)
        RelayImport.pending
            .sink { [weak self] request in
                guard let self else { return }
                relayRequest = request
                if request != nil {
                    showRemoteAccess()
                    askAboutRelay()
                }
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: SystemAlert.didDisappear)
            // A turn later, once whoever showed the alert has let go of it.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.askAboutRelay() }
            .store(in: &subscriptions)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        askAboutRelay()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            onDismiss()
        }
    }

    private func showRemoteAccess() {
        guard !viewControllers.contains(where: { $0 is RemoteAccessController }) else { return }
        pushViewController(RemoteAccessController(), animated: viewIfLoaded?.window != nil)
    }

    private func showFonts() {
        #if !targetEnvironment(macCatalyst) && !GHOST_REMOTE
            guard !viewControllers.contains(where: { $0 is FontListController }) else { return }
            pushViewController(FontListController(), animated: viewIfLoaded?.window != nil)
        #endif
    }

    /// Waits for an alert that came up meanwhile instead of taking its place.
    private func askAboutRelay() {
        guard let request = relayRequest, relayQuestion == nil, let window = viewIfLoaded?.window,
              !SystemAlert.isShowing(in: window)
        else { return }
        let question = RelayImport.alert(for: request) { [weak self] in
            self?.relayQuestion = nil
            self?.relayRequest = nil
            RelayImport.pending.send(nil)
        }
        relayQuestion = question
        question.present(in: window)
    }
}
