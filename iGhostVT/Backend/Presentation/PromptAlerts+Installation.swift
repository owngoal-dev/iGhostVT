//
//  PromptAlerts+Installation.swift
//  iGhostVT
//

import Foundation

/// The questions about the installed copy itself, which Ghost Remote never asks.
extension PromptAlerts {
    static func relocation(_ agent: MacLaunchAgent, finish: @escaping () -> Void) -> SystemAlert {
        let alert = SystemAlert(
            title: "Move iGhostVT to Applications?",
            message: """
            iGhostVT works from your Applications folder, so your \
            terminals keep running after you close this window. It can \
            move itself there and reopen.
            """,
            isUnasked: true,
            actions: [
                AlertAction("Quit") {
                    finish()
                    agent.quit()
                },
                AlertAction("Move", isDefault: true) {
                    finish()
                    agent.moveToApplications()
                },
            ],
        )
        // Quit is no way to cancel: neither Escape nor closing the window presses it.
        alert.onDismissUnanswered = finish
        return alert
    }

    static func updated(finish: @escaping () -> Void) -> SystemAlert {
        SystemAlert(
            title: "iGhostVT Was Updated",
            message: "This is still the old version. Quit iGhostVT and open it again to use the new one.",
            isUnasked: true,
            actions: [
                AlertAction("Later", role: .cancel, handler: finish),
                AlertAction("Quit", isDefault: true) {
                    finish()
                    AppTermination.terminate()
                },
            ],
        )
    }
}
