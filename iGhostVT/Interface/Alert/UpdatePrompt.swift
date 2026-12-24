import SwiftUI

extension View {
    func updatePrompt(_ notice: UpdateNotice) -> some View {
        modifier(WindowAlertPresenter(
            when: notice.$isPending,
            onFinish: { notice.isPending = false },
            makeAlert: PromptAlerts.updated,
        ))
    }
}
