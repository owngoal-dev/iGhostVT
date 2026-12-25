//
//  TabManager+LaunchAgent.swift
//  iGhostVT
//

import Combine
import Foundation

extension TabManager {
    /// Takes back what the Mac helper holds once it is there, or back in its new version, and opens the tab still owed
    /// when it is not coming. `then` runs after each change.
    func followLaunchAgent(
        isSceneActive: @escaping @MainActor () -> Bool,
        then: @escaping @MainActor () -> Void = {},
    ) -> AnyCancellable {
        MacLaunchAgent.shared.$status
            .removeDuplicates()
            // Skip initial replay so connecting doesn't begin before scene activation.
            .dropFirst()
            // `$status` sends ahead of the write, and what is called here reads `status` back: still replacing the
            // helper, it would do nothing, and nobody calls again.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch status {
                    case .enabled:
                        if isSceneActive() {
                            self.noteSceneActive()
                        }
                        self.retryFailedTabs()
                        self.resumeLeftovers()
                        HostSessionWatcher.shared.check()
                    case .rebinding:
                        break
                    default:
                        self.openOwedFreshTab()
                    }
                    then()
                }
            }
    }
}
