import Combine
import SwiftUI
import UIKit

/// Handles opened `.vtrpsc` relay configs by validating and prompting inside Settings ▸ Remote Access
/// (never over a terminal, where alerts do not stack and would dismiss active prompts).
@MainActor
enum RelayImport {
    enum Request {
        case review(RelayConfiguration)
        case unusable(String)
    }

    static let pending = CurrentValueSubject<Request?, Never>(nil)
    static var remoteAccessOnScreen = 0

    static func isConfiguration(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == RelayConfiguration.fileExtension
    }

    static func open(_ url: URL, in window: UIWindow?) {
        let request = read(url)
        #if os(macOS) || targetEnvironment(macCatalyst)
            pending.send(request)
            SettingsWindow.open(showing: .remote)
        #else
            guard let window = (window ?? keyWindow) as? TerminalWindow else { return }
            waiting = request
            waitingWindow = window
            deliver()
        #endif
    }

    private static func read(_ url: URL) -> Request {
        let isScoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if isScoped {
            url.stopAccessingSecurityScopedResource()
        }
        // Remove private-key copies shared into Documents/Inbox; leave files opened in place alone.
        if url.path.contains("/Documents/Inbox/") {
            try? FileManager.default.removeItem(at: url)
        }
        do {
            guard let data else { throw RelayConfiguration.ParseError.notConfiguration }
            let configuration = try RelayConfiguration(data: data)
            AppLog.info(
                .transport,
                "opened a relay configuration for \(configuration.name) at \(configuration.endpointDescription)"
            )
            return .review(configuration)
        } catch {
            AppLog.info(.transport, "opened a file that is not a usable relay configuration: \(error)")
            return .unusable(error.localizedDescription)
        }
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
        /// A request whose window is busy asking something else, and that
        /// window; a window closed meanwhile takes the request with it.
        private static var waiting: Request?
        private static weak var waitingWindow: TerminalWindow?
        private static var alertObserver: NSObjectProtocol?

        /// Waits for any active alert to finish before opening Settings (never preempts a tab alert).
        private static func deliver() {
            guard let request = waiting else { return }
            guard let window = waitingWindow else {
                waiting = nil
                return
            }
            guard !AlertViewController.isShowing(in: window) else {
                if alertObserver == nil {
                    alertObserver = NotificationCenter.default.addObserver(
                        forName: AlertViewController.didDisappear,
                        object: nil,
                        queue: .main,
                    ) { _ in
                        // Defer one turn so the alert's presenter releases it first.
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated { deliver() }
                        }
                    }
                }
                return
            }
            waiting = nil
            pending.send(request)
            showSettings(in: window, attempt: 0)
        }

        /// Opens the settings sheet once the root view controller is free of other presentations.
        private static func showSettings(in window: TerminalWindow, attempt: Int) {
            guard pending.value != nil else { return }
            let interface = window.interface
            guard !interface.showsSettingsSheet else { return }
            interface.closeSwitcher()
            guard window.rootViewController?.presentedViewController == nil else {
                guard attempt < 20 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    MainActor.assumeIsolated { showSettings(in: window, attempt: attempt + 1) }
                }
                return
            }
            interface.showsSettingsSheet = true
        }

        private static var keyWindow: UIWindow? {
            let windows = UIApplication.shared.connectedWindows
            return windows.first(where: \.hasKeyboard) ?? windows.first
        }
    #endif

    /// The question for `request`. Every answer calls `finish`.
    fileprivate static func alert(for request: Request, finish: @escaping () -> Void) -> AlertViewController {
        let configuration: RelayConfiguration
        switch request {
        case let .unusable(message):
            let alert = AlertViewController(
                title: "Unable to Use This Relay",
                message: "\(message)",
                actions: [AlertAction("Done", kind: .highlighted, handler: finish)],
            )
            alert.onDismissUnanswered = finish
            return alert
        case let .review(reviewed):
            configuration = reviewed
        }

        let current = RelayConfigurationStore.current
        if current == configuration {
            let alert = AlertViewController(
                title: "Relay Already in Use",
                message: "This device already uses “\(configuration.name)”.",
                actions: [AlertAction("Done", kind: .highlighted, handler: finish)],
            )
            alert.onDismissUnanswered = finish
            return alert
        }
        let cancel = AlertAction("Cancel", handler: finish)
        let save = AlertAction("Use Relay", kind: .highlighted) {
            finish()
            do {
                try RelayConfigurationStore.save(configuration)
            } catch {
                AppLog.error(.transport, "could not save the relay configuration: \(error)")
            }
        }
        // Same relay and key: only the address moved. A rotated key is a
        // new configuration even under the same relay id.
        if let current, current.relayID == configuration.relayID, current.key == configuration.key {
            return AlertViewController(
                title: "Update the Relay “\(configuration.name)”?",
                message: "Its address becomes \(configuration.endpointDescription).",
                actions: [cancel, save],
            )
        } else if let current {
            return AlertViewController(
                title: "Replace the Relay “\(current.name)”?",
                message: "This device will use “\(configuration.name)” at \(configuration.endpointDescription) instead. Devices reach each other through it when they are not on the same network.",
                actions: [cancel, save],
            )
        } else {
            return AlertViewController(
                title: "Use the Relay “\(configuration.name)”?",
                message: "Devices with remote access reach each other through \(configuration.endpointDescription) when they are not on the same network. Paired devices still need their pairing.",
                actions: [cancel, save],
            )
        }
    }
}

extension View {
    /// Asks about the relay file opened last (`RelayImport.pending`), in
    /// this view's window. One per settings presentation — the iPhone and
    /// iPad sheet, the Mac's Remote pane — so a file is asked about once
    /// however deep the sheet's navigation is.
    func relayImportPrompt() -> some View {
        modifier(WindowAlertPresenter(
            requests: RelayImport.pending,
            onFinish: { RelayImport.pending.send(nil) },
            makeAlert: { request, finish in RelayImport.alert(for: request, finish: finish) },
        ))
    }
}
