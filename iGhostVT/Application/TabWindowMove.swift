//
//  TabWindowMove.swift
//  iGhostVT
//

import UIKit

/// Moves a tab between windows, a remote one like a local one: the window it leaves detaches the session and the one
/// it joins attaches to it (`TabManager.take`; `sessionBusy` retries cover racing links).
@MainActor
enum TabWindowMove {
    /// A tab about to move, and the window it is open in.
    struct Source {
        let tab: TerminalTab
        let window: TabManager
    }

    /// Must match `NSUserActivityTypes` in both apps' `Info.plist`.
    static let activityType = "wiki.qaq.ighostvt.move-tab"
    /// The tab's own id, which is good for one move: a scene restored with an old activity finds no such tab, and no
    /// session or device is named to whatever else the drag passes over.
    private static let tabKey = "tab"
    private static let originXKey = "originX"
    private static let originYKey = "originY"

    static var isAvailable: Bool {
        UIApplication.shared.supportsMultipleScenes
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
        for window in ShortcutBridge.tabManagers() {
            if let tab = window.tabs.first(where: { $0.id == id }) {
                return Source(tab: tab, window: window)
            }
        }
        return nil
    }

    static func activity(for tab: TerminalTab, in tabManager: TabManager) -> NSUserActivity? {
        guard canMove(tab, in: tabManager) else { return nil }
        let activity = NSUserActivity(activityType: activityType)
        activity.title = tab.displayTitle
        activity.userInfo = [tabKey: tab.id.uuidString]
        return activity
    }

    static func moveToNewWindow(_ tab: TerminalTab, from tabManager: TabManager, origin: CGPoint? = nil) {
        guard let activity = activity(for: tab, in: tabManager) else { return }
        if let origin {
            activity.userInfo?[originXKey] = NSNumber(value: Double(origin.x))
            activity.userInfo?[originYKey] = NSNumber(value: Double(origin.y))
        }
        let options = UIScene.ActivationRequestOptions()
        options.requestingScene = tabManager.windowScene
        AppLog.info(
            .tabs,
            "tab \(tab.id) asks for a new window, session \(TabManager.describeSession(of: tab))"
        )
        UIApplication.shared.requestSceneSessionActivation(
            nil,
            userActivity: activity,
            options: options,
            errorHandler: { error in
                AppLog.error(.tabs, "new window for tab \(tab.id) refused: \(error.localizedDescription)")
            },
        )
    }

    /// The tab a new window was asked for, if it is still open and can move.
    static func source(in activities: Set<NSUserActivity>) -> Source? {
        for activity in activities where activity.activityType == activityType {
            guard let id = (activity.userInfo?[tabKey] as? String).flatMap(UUID.init(uuidString:)),
                  let source = source(ofTab: id), canMerge(source.tab)
            else {
                AppLog.info(.tabs, "the tab a new window was asked for is gone or cannot move now")
                continue
            }
            return source
        }
        return nil
    }

    static func origin(in activities: Set<NSUserActivity>) -> CGPoint? {
        for activity in activities where activity.activityType == activityType {
            if let x = activity.userInfo?[originXKey] as? NSNumber,
               let y = activity.userInfo?[originYKey] as? NSNumber
            {
                return CGPoint(x: x.doubleValue, y: y.doubleValue)
            }
        }
        return nil
    }

    static func otherWindows(than excluded: TabManager) -> [TabManager] {
        UIApplication.shared.connectedScenes
            .compactMap { ($0.delegate as? SceneDelegate)?.tabManager }
            .filter { $0 !== excluded && $0.windowScene != nil }
    }

    /// Into the slot of `neighbor`, or last.
    static func merge(_ source: Source, into destination: TabManager, inSlotOf neighbor: TerminalTab? = nil) {
        // A window closed under the drag would keep the session where nobody can see it.
        guard source.window !== destination, canMerge(source.tab), let scene = destination.windowScene else { return }
        AppLog.info(
            .tabs,
            "tab \(source.tab.id) joins another window, session \(TabManager.describeSession(of: source.tab))"
        )
        destination.take(source, inSlotOf: neighbor)
        UIApplication.shared.requestSceneSessionActivation(scene.session, userActivity: nil, options: nil)
        closeIfEmpty(source.window)
    }

    /// A window whose last tab moved away goes with it.
    static func closeIfEmpty(_ window: TabManager) {
        guard window.tabs.isEmpty, let scene = window.windowScene else { return }
        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
    }
}
