//
//  TabWindowMove.swift
//  iGhostVT
//

import UIKit

/// Moves a tab between windows by detaching its daemon session in the source
/// and attaching by session ID in the destination (`sessionBusy` retries cover racing links).
@MainActor
enum TabWindowMove {
    /// Must match `NSUserActivityTypes` in `Info.plist`.
    static let activityType = "wiki.qaq.ighostvt.move-tab"
    private static let sessionKey = "session"
    private static let originXKey = "originX"
    private static let originYKey = "originY"

    static var isAvailable: Bool {
        UIApplication.shared.supportsMultipleScenes
    }

    static func canMove(_ tab: TerminalTab, in tabManager: TabManager) -> Bool {
        isAvailable && tab.daemonSessionID != nil && tabManager.tabs.count > 1
    }

    static func activity(for tab: TerminalTab, in tabManager: TabManager) -> NSUserActivity? {
        guard canMove(tab, in: tabManager), let sessionID = tab.daemonSessionID else { return nil }
        let activity = NSUserActivity(activityType: activityType)
        activity.title = tab.displayTitle
        activity.userInfo = [sessionKey: NSNumber(value: sessionID)]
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
            "tab \(tab.id) asks for a new window, session \(tab.daemonSessionID.map(String.init) ?? "none")"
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

    static func sessionID(in activities: Set<NSUserActivity>) -> UInt64? {
        for activity in activities where activity.activityType == activityType {
            if let number = activity.userInfo?[sessionKey] as? NSNumber {
                return number.uint64Value
            }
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

    static func canMerge(_ tab: TerminalTab) -> Bool {
        isAvailable && tab.daemonSessionID != nil
    }

    static func otherWindows(than excluded: TabManager) -> [TabManager] {
        UIApplication.shared.connectedScenes
            .compactMap { ($0.delegate as? SceneDelegate)?.tabManager }
            .filter { $0 !== excluded && $0.windowScene != nil }
    }

    static func merge(_ tab: TerminalTab, from source: TabManager, into destination: TabManager) {
        guard canMerge(tab), let sessionID = tab.daemonSessionID else { return }
        AppLog.info(.tabs, "tab \(tab.id) joins another window, session \(sessionID)")
        source.detach(tab, reason: "handing off")
        destination.openTab(attachingTo: sessionID)
        if let scene = destination.windowScene {
            UIApplication.shared.requestSceneSessionActivation(scene.session, userActivity: nil, options: nil)
        }
        if source.tabs.isEmpty, let scene = source.windowScene {
            UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
        }
    }

    static func releaseSource(of sessionID: UInt64, into destination: TabManager) {
        for manager in otherWindows(than: destination) {
            if let tab = manager.tabs.first(where: { $0.daemonSessionID == sessionID }) {
                manager.detach(tab, reason: "handing off")
                return
            }
        }
        AppLog.info(.tabs, "moved session \(sessionID) was in no open window")
    }
}
