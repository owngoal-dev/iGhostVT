//
//  TabWindowMove+Scenes.swift
//  iGhostVT
//

import UIKit

/// How a new window's scene learns which tab it was opened for.
extension TabWindowMove {
    /// Must match `NSUserActivityTypes` in both apps' `Info.plist`.
    static let activityType = "\(AppEdition.identifierPrefix).move-tab"
    /// The tab's own id, which is good for one move: a scene restored with an old activity finds no such tab, and no
    /// session or device is named to whatever else the drag passes over.
    private static let tabKey = "tab"
    private static let originXKey = "originX"
    private static let originYKey = "originY"

    static func activity(for tab: TerminalTab, in tabManager: TabManager, at origin: CGPoint? = nil) -> NSUserActivity? {
        guard canMove(tab, in: tabManager) else { return nil }
        let activity = NSUserActivity(activityType: activityType)
        activity.title = tab.displayTitle
        activity.userInfo = [tabKey: tab.id.uuidString]
        if let origin {
            activity.userInfo?[originXKey] = NSNumber(value: Double(origin.x))
            activity.userInfo?[originYKey] = NSNumber(value: Double(origin.y))
        }
        return activity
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
}
