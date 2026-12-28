import SwiftUI

extension View {
    func clipboardConfirmation(_ tabManager: TabManager) -> some View {
        modifier(WindowAlertPresenter(
            requests: tabManager.$clipboardRequests.map(\.first?.request),
            makeAlert: { request, finish in
                PromptAlerts.clipboard(request) { allowed in
                    finish()
                    tabManager.finish(request, allowed: allowed)
                }
            },
        ))
    }
}
