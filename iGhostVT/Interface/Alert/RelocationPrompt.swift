import Combine
import SwiftUI

extension View {
    func relocationPrompt(_ agent: MacLaunchAgent) -> some View {
        modifier(WindowAlertPresenter(
            when: agent.$status.removeDuplicates().map { $0 == .needsRelocation },
            makeAlert: { finish in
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
                return alert
            },
        ))
    }
}
