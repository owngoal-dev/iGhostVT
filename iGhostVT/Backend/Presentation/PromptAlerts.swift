//
//  PromptAlerts.swift
//  iGhostVT
//

import Foundation
import GhosttyTerminal

/// The questions a terminal window asks: closing a tab, the clipboard, moving the app, and an update on disk.
@MainActor
enum PromptAlerts {
    static func closeTab(
        _ tab: TerminalTab,
        in tabManager: TabManager,
        finish: @escaping () -> Void,
    ) -> AlertViewController {
        if let hostName = tab.remoteHostName {
            return AlertViewController(
                title: "Close “\(tab.displayTitle)”?",
                message: "The terminal can keep running on “\(hostName)”.",
                // Detach leads as Return's default; Cancel stays last as the unanswered-dismissal fallback.
                actions: [
                    AlertAction("Detach Session", kind: .highlighted, closesTab: true) {
                        tabManager.detach(tab)
                        finish()
                    },
                    AlertAction("Terminate Session", kind: .filled, closesTab: true) {
                        tabManager.close(tab, from: .confirmation)
                        finish()
                    },
                    AlertAction("Cancel", handler: finish),
                ],
            )
        }
        let message: String.LocalizationValue = if !tab.isRemote, let holder = tab.store.heldBy {
            "This also ends it on “\(holder)”."
        } else {
            "This closes the tab and stops everything running in it."
        }
        return AlertViewController(
            title: "Close “\(tab.displayTitle)”?",
            message: message,
            actions: [
                AlertAction("Cancel", handler: finish),
                AlertAction("Close Tab", kind: .highlighted, closesTab: true) {
                    tabManager.close(tab, from: .confirmation)
                    finish()
                },
            ],
        )
    }

    /// Confirms libghostty's OSC 52 clipboard and unsafe-paste requests; libghostty denies unanswered ones silently.
    static func clipboard(
        _ request: TerminalClipboardConfirmationRequest,
        finish: @escaping () -> Void,
    ) -> AlertViewController {
        AlertViewController(
            title: title(for: request.kind),
            message: message(for: request),
            actions: [
                AlertAction("Deny") {
                    request.respond(allow: false)
                    finish()
                },
                AlertAction("Allow", kind: .highlighted) {
                    request.respond(allow: true)
                    finish()
                },
            ],
        )
    }

    private static func title(for kind: TerminalClipboardRequestKind) -> String.LocalizationValue {
        switch kind {
        case .osc52Read: "Allow Clipboard Access?"
        case .osc52Write: "Allow Clipboard Change?"
        case .paste: "Paste Unsafe Text?"
        }
    }

    private static func message(for request: TerminalClipboardConfirmationRequest) -> String.LocalizationValue {
        let preview = preview(of: request.contents)
        switch request.kind {
        case .osc52Read:
            return "A program in this terminal wants to read the clipboard: \(preview)"
        case .osc52Write:
            return "A program in this terminal wants to replace the clipboard with: \(preview)"
        case .paste:
            return "This text contains line breaks or hidden characters that the program may run as commands: \(preview)"
        }
    }

    /// Slice before flattening because pasted text can be large on the main thread.
    private static func preview(of contents: String) -> String {
        let limit = 120
        let head = contents.prefix(limit + 1)
        let flattened = head.prefix(limit)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .joined(separator: " ⏎ ")
        return head.count > limit ? "“\(flattened)…”" : "“\(flattened)”"
    }

    static func relocation(_ agent: MacLaunchAgent, finish: @escaping () -> Void) -> AlertViewController {
        let alert = AlertViewController(
            title: "Move iGhostVT to Applications?",
            message: """
            iGhostVT works from your Applications folder, so your \
            terminals keep running after you close this window. It can \
            move itself there and reopen.
            """,
            actions: [
                AlertAction("Quit") {
                    finish()
                    agent.quit()
                },
                AlertAction("Move", kind: .highlighted) {
                    finish()
                    agent.moveToApplications()
                },
            ],
        )
        // Window close dismisses without an answer; clear the slot instead of running Quit.
        alert.onDismissUnanswered = finish
        #if os(macOS)
            // Nor on Escape.
            alert.cancelAction = nil
        #endif
        return alert
    }

    static func updated(finish: @escaping () -> Void) -> AlertViewController {
        AlertViewController(
            title: "iGhostVT Was Updated",
            message: "This is still the old version. Quit iGhostVT and open it again to use the new one.",
            actions: [
                AlertAction("Later", handler: finish),
                AlertAction("Quit", kind: .highlighted) {
                    finish()
                    AppTermination.terminate()
                },
            ],
        )
    }
}
