import SwiftUI

extension View {
    func closeTabConfirmation(_ tabManager: TabManager) -> some View {
        modifier(WindowAlertPresenter(
            requests: tabManager.$closeRequest,
            onFinish: { tabManager.closeRequest = nil },
            makeAlert: { tab, finish in
                if let hostName = tab.remoteHostName {
                    return AlertViewController(
                        title: "Close “\(tab.displayTitle)”?",
                        message: "The terminal can keep running on “\(hostName)”.",
                        // Detach leads as Return's default; Cancel stays last as the unanswered-dismissal fallback.
                        actions: [
                            AlertAction("Detach Session", kind: .highlighted) {
                                tabManager.detach(tab)
                                finish()
                            },
                            AlertAction("Terminate Session", kind: .filled) {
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
                        AlertAction("Close Tab", kind: .highlighted) {
                            tabManager.close(tab, from: .confirmation)
                            finish()
                        },
                    ],
                )
            },
        ))
    }
}
