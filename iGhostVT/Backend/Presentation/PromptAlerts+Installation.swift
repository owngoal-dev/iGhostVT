//
//  PromptAlerts+Installation.swift
//  iGhostVT
//

import Foundation

/// The questions about the installed copy itself, which Ghost Remote never asks.
extension PromptAlerts {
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
