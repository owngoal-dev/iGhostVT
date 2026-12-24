import Combine
import SwiftUI

extension View {
    func relocationPrompt(_ agent: MacLaunchAgent) -> some View {
        modifier(WindowAlertPresenter(
            when: agent.$status.removeDuplicates().map { $0 == .needsRelocation },
            makeAlert: { PromptAlerts.relocation(agent, finish: $0) },
        ))
    }
}
