import Foundation

/// Holds an iOS background task while backgrounded with open remote tabs so brief app switches do not drop links.
@MainActor
enum RemoteBackgroundGrace {
    static func install() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
            guard observers.isEmpty else { return }
            let center = NotificationCenter.default
            observers = [
                center.addObserver(
                    forName: UIApplication.didEnterBackgroundNotification,
                    object: nil,
                    queue: .main
                ) { _ in
                    MainActor.assumeIsolated { begin() }
                },
                center.addObserver(
                    forName: UIApplication.willEnterForegroundNotification,
                    object: nil,
                    queue: .main
                ) { _ in
                    MainActor.assumeIsolated { end(reason: "back in the foreground") }
                },
            ]
        #endif
    }

    static func noteTabsChanged() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
            guard task != .invalid, !hasRemoteTab else { return }
            end(reason: "no remote tab left")
        #endif
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
        private static var task: UIBackgroundTaskIdentifier = .invalid
        private static var observers: [NSObjectProtocol] = []

        private static var hasRemoteTab: Bool {
            AppWindows.tabManagers().contains { $0.tabs.contains(where: \.isRemote) }
        }

        private static func begin() {
            guard task == .invalid, hasRemoteTab else { return }
            task = UIApplication.shared.beginBackgroundTask(withName: "Remote tabs") {
                MainActor.assumeIsolated { end(reason: "time is up") }
            }
            guard task != .invalid else { return }
            // `backgroundTimeRemaining` can be `DBL_MAX` before settling; avoid trapping on `Int(...)`.
            let remaining = UIApplication.shared.backgroundTimeRemaining
            let budget = remaining < 3600 ? "up to \(Int(remaining)) s" : "as long as iOS allows"
            AppLog.info(.transport, "in the background with remote tabs open, keeping their links for \(budget)")
        }

        private static func end(reason: String) {
            guard task != .invalid else { return }
            AppLog.info(.transport, "background grace for remote tabs over: \(reason)")
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
    #endif
}
