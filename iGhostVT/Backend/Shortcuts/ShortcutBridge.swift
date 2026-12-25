//
//  ShortcutBridge.swift
//  iGhostVT
//

import Foundation

/// Bridges foreground intents to active `TabManager` scenes.
@MainActor
enum ShortcutBridge {
    private static let sceneWait: UInt64 = 3_000_000_000

    /// The frontmost window, waiting briefly for one to exist.
    static func frontTabManager() async throws -> TabManager {
        let deadline = DispatchTime.now().uptimeNanoseconds + sceneWait
        while true {
            if let manager = AppWindows.tabManagers().first {
                return manager
            }
            if DispatchTime.now().uptimeNanoseconds >= deadline {
                throw ShortcutError.noWindow
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// The tab attached to `sessionID`, in whichever window has it.
    private static func tab(for sessionID: UInt64) -> (TabManager, TerminalTab)? {
        for manager in AppWindows.tabManagers() {
            if let tab = manager.tabs.first(where: { $0.daemonSessionID == sessionID }) {
                return (manager, tab)
            }
        }
        return nil
    }

    /// Brings the session's tab to the front, attaching it to a new tab in
    /// the frontmost window when no tab has it. A session another window
    /// is showing brings that window forward.
    @discardableResult
    static func showSession(_ sessionID: UInt64, closesIfSessionIsGone: Bool = false) async throws -> TerminalTab {
        if let (manager, tab) = tab(for: sessionID) {
            manager.activate(tab)
            #if os(iOS) && !targetEnvironment(macCatalyst)
                // Already being used: asking for it again could move the windows around it.
                if manager.windowScene?.activationState == .foregroundActive {
                    return tab
                }
            #endif
            AppWindows.bringForward(manager)
            return tab
        }
        let manager = try await frontTabManager()
        return manager.openTab(attachingTo: sessionID, closesIfSessionIsGone: closesIfSessionIsGone)
    }

    /// The frontmost window's active tab's session — what a new tab opened
    /// from a Shortcut inherits its directory from, as ⌘T would.
    static func activeSessionID() -> UInt64? {
        AppWindows.tabManagers().first?.activeTab?.daemonSessionID
    }

    /// Opens a plain new tab in the frontmost window, the way ⌘T does.
    static func openNewTab() async throws -> TerminalTab {
        let manager = try await frontTabManager()
        // Only Ghost Remote with no device paired opens no tab.
        guard let tab = manager.newTab() else { throw ShortcutError.noWindow }
        return tab
    }

    /// Opens a tab on a paired device in the frontmost window (remote
    /// access): a fresh shell there, in its home or in `directory`.
    @discardableResult
    static func openRemoteTab(hostID: String, directory: TerminalDirectory? = nil) async throws -> TerminalTab {
        let manager = try await frontTabManager()
        guard let tab = manager.newTab(.remote(hostID: hostID, directory: directory)) else {
            throw ShortcutError.noWindow
        }
        return tab
    }

    /// The same, for a terminal the device already has open.
    @discardableResult
    static func openRemoteTab(hostID: String, attachingTo sessionID: UInt64) async throws -> TerminalTab {
        let manager = try await frontTabManager()
        return manager.openRemoteTab(attachingTo: sessionID, hostID: hostID)
    }
}
