import SwiftUI

extension View {
    func clipboardConfirmation(_ tabManager: TabManager) -> some View {
        modifier(WindowAlertPresenter(
            requests: tabManager.$clipboardRequests.map(\.first),
            onFinish: { tabManager.finishClipboardRequest() },
            makeAlert: PromptAlerts.clipboard,
        ))
    }
}
