//
//  SessionActivityController.swift
//  iGhostVT
//

#if !targetEnvironment(macCatalyst) && canImport(ActivityKit)
    import ActivityKit
#endif
import Foundation

/// Mirrors open tabs, detached daemon sessions, and remote access status into a single iOS Live Activity.
@MainActor
final class SessionActivityController {
    static let shared = SessionActivityController()

    struct WindowSnapshot {
        var tabs: [TerminalTab]
        var activeTabID: UUID?
    }

    var remoteAccess: RemoteAccessStatus? {
        didSet {
            if remoteAccess != oldValue {
                refresh()
            }
        }
    }

    private init() {}

    #if !targetEnvironment(macCatalyst) && canImport(ActivityKit)
        /// ActivityKit state budget and UI cap both limit displayed rows to four.
        private static let listLimit = 4
        private var windows: [ObjectIdentifier: () -> WindowSnapshot?] = [:]
        /// Prevents late scene-teardown refreshes from recreating the activity during quit.
        private static var isClosedForQuit = false

        func register(_ key: AnyObject, snapshot: @escaping () -> WindowSnapshot?) {
            windows[ObjectIdentifier(key)] = snapshot
            refresh()
        }

        func refresh() {
            guard #available(iOS 16.2, *), !Self.isClosedForQuit else { return }
            let state = currentState()
            Task { await Self.apply(state) }
        }

        @available(iOS 16.2, *)
        private func currentState() -> TerminalSessionAttributes.ContentState {
            var sessions: [TerminalSessionAttributes.Session] = []
            var attachedIDs: Set<UInt64> = []

            for (key, snapshot) in windows {
                guard let window = snapshot() else {
                    windows.removeValue(forKey: key)
                    continue
                }
                for tab in window.tabs {
                    if tab.isRemote {
                        sessions.append(session(for: tab, number: nil, activeTabID: window.activeTabID))
                        continue
                    }
                    // Prefer `tab.daemonSessionID` so resuming tabs aren't counted as detached before attach completes.
                    let number = tab.daemonSessionID
                        ?? (tab.store.activeTransport as? XPCDaemonTransport)?.currentSessionID
                    if let number {
                        attachedIDs.insert(number)
                    }
                    sessions.append(session(for: tab, number: number, activeTabID: window.activeTabID))
                }
            }

            let detached = DaemonSessionDirectory.shared.sessions
                .filter { !attachedIDs.contains($0.id) }
                .count
            return TerminalSessionAttributes.ContentState(
                sessions: Array(sessions.prefix(Self.listLimit)),
                overflowCount: max(0, sessions.count - Self.listLimit),
                detachedCount: detached,
                remoteAccess: remoteAccess.map {
                    TerminalSessionAttributes.RemoteAccess(
                        hostName: $0.hostName ?? "",
                        connectedCount: $0.connectedCount,
                        isPairing: $0.pairingCode != nil,
                    )
                },
            )
        }

        @available(iOS 16.2, *)
        private func session(
            for tab: TerminalTab,
            number: UInt64?,
            activeTabID: UUID?,
        ) -> TerminalSessionAttributes.Session {
            TerminalSessionAttributes.Session(
                id: tab.id.uuidString,
                title: tab.reportedTitle,
                directory: tab.displayDirectory,
                shell: tab.isRemote ? "" : Self.configuredShellName,
                process: tab.store.processName.isEmpty ? nil : tab.store.processName,
                number: number,
                status: Self.status(for: tab.store.status),
                isActive: tab.id == activeTabID,
            )
        }

        private static var configuredShellName: String {
            guard let path = UserDefaults.standard.string(forKey: "Shell.path"),
                  !path.isEmpty
            else { return "" }
            return (path as NSString).lastPathComponent
        }

        @available(iOS 16.2, *)
        private static func status(
            for status: TerminalSessionStore.Status,
        ) -> TerminalSessionAttributes.Session.Status {
            switch status {
            case .idle, .connecting: .starting
            case .connected, .elsewhere: .live
            case .failed: .failed
            }
        }

        /// Synchronously ends active Live Activities before `applicationWillTerminate` exits.
        static func endForQuit(timeout: TimeInterval = 1) {
            isClosedForQuit = true
            guard #available(iOS 16.2, *) else { return }
            let activities = Activity<TerminalSessionAttributes>.activities
            guard !activities.isEmpty else { return }
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                for activity in activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
                done.signal()
            }
            _ = done.wait(timeout: .now() + timeout)
        }

        @available(iOS 16.2, *)
        private static func apply(_ state: TerminalSessionAttributes.ContentState) async {
            guard !isClosedForQuit else { return }
            let existing = Activity<TerminalSessionAttributes>.activities

            guard state.totalCount > 0 || state.remoteAccess != nil else {
                for activity in existing {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
                return
            }

            let content = ActivityContent(state: state, staleDate: nil)
            if let activity = existing.first {
                await activity.update(content)
                return
            }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            _ = try? Activity.request(
                attributes: TerminalSessionAttributes(),
                content: content,
            )
        }
    #else
        func register(_: AnyObject, snapshot _: @escaping () -> WindowSnapshot?) {}
        func refresh() {}
        static func endForQuit(timeout _: TimeInterval = 1) {}
    #endif
}
