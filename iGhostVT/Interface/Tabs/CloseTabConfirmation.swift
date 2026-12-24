import SwiftUI

extension View {
    func closeTabConfirmation(_ tabManager: TabManager) -> some View {
        modifier(WindowAlertPresenter(
            requests: tabManager.$closeRequest,
            onFinish: { tabManager.closeRequest = nil },
            makeAlert: { PromptAlerts.closeTab($0, in: tabManager, finish: $1) },
        ))
    }
}
