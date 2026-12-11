import Combine
import SwiftUI

/// Tracks when the running binary was replaced on disk (`ExecutableWatch`) so the user is prompted to relaunch.
@MainActor
final class UpdateNotice: ObservableObject {
    static let shared = UpdateNotice()
    @Published var isPending = false
    /// Set by `MacLaunchAgent` during self-update relaunch to suppress the prompt.
    var isRelaunching = false
}

extension View {
    func updatePrompt(_ notice: UpdateNotice) -> some View {
        modifier(WindowAlertPresenter(
            when: notice.$isPending,
            onFinish: { notice.isPending = false },
            makeAlert: { finish in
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
            },
        ))
    }
}
