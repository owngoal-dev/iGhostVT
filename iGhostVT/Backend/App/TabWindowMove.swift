//
//  TabWindowMove.swift
//  iGhostVT
//

import Foundation

/// Moves a tab between windows, a remote one like a local one: the window it leaves detaches the session and the one
/// it joins attaches to it (`TabManager.take`; `sessionBusy` retries cover racing links).
@MainActor
enum TabWindowMove {
    /// A tab about to move, and the window it is open in.
    struct Source {
        let tab: TerminalTab
        let window: TabManager
    }

    static var isAvailable: Bool {
        AppWindows.supportsMultipleWindows
    }

    /// Only a tab attached to its session right now changes windows: one still reaching for it, or that sees it in use
    /// on another device, would take it from there. A transfer under way would be cut off, and a device no longer
    /// paired answers only the connection it already has.
    static func canMerge(_ tab: TerminalTab) -> Bool {
        guard isAvailable, tab.sessionID != nil, tab.store.status == .connected,
              tab.store.zmodemTransfer?.phase != .active
        else { return false }
        return tab.remoteHostID.map { PairedRemoteHostStore.host(id: $0) != nil } ?? true
    }

    static func canMove(_ tab: TerminalTab, in tabManager: TabManager) -> Bool {
        tabManager.tabs.count > 1 && canMerge(tab)
    }

    static func source(ofTab id: UUID) -> Source? {
        for window in AppWindows.tabManagers() {
            if let tab = window.tabs.first(where: { $0.id == id }) {
                return Source(tab: tab, window: window)
            }
        }
        return nil
    }

    static func moveToNewWindow(_ tab: TerminalTab, from tabManager: TabManager, origin: CGPoint? = nil) {
        guard canMove(tab, in: tabManager) else { return }
        AppLog.info(
            .tabs,
            "tab \(tab.id) asks for a new window, session \(TabManager.describeSession(of: tab))"
        )
        AppWindows.openWindow(for: tab, from: tabManager, at: origin)
    }

    static func otherWindows(than excluded: TabManager) -> [TabManager] {
        AppWindows.tabManagers().filter { $0 !== excluded }
    }

    /// Into the slot of `neighbor`, or last.
    static func merge(_ source: Source, into destination: TabManager, inSlotOf neighbor: TerminalTab? = nil) {
        // A window closed under the drag would keep the session where nobody can see it.
        guard canMerge(source.tab), otherWindows(than: source.window).contains(where: { $0 === destination }) else { return }
        AppLog.info(
            .tabs,
            "tab \(source.tab.id) joins another window, session \(TabManager.describeSession(of: source.tab))"
        )
        destination.take(source, inSlotOf: neighbor)
        AppWindows.bringForward(destination)
        closeIfEmpty(source.window)
    }

    /// A window whose last tab moved away goes with it.
    static func closeIfEmpty(_ window: TabManager) {
        if window.tabs.isEmpty {
            AppWindows.closeWindow(of: window)
        }
    }
}
