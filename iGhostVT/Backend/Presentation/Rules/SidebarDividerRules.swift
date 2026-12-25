//
//  SidebarDividerRules.swift
//  iGhostVT
//

import CoreGraphics

/// Which touches move the line between the sidebar and the terminal, and how far they take it.
enum SidebarDividerRules {
    /// The range `SidebarState.clampWidth` keeps to; a drag stops at it before anything is stored.
    static let widthRange: ClosedRange<CGFloat> = 240 ... 420

    /// On the sidebar's side, short of where a row swipe usually starts.
    static let reachOverSidebar: CGFloat = 20
    /// On the terminal's side: about two columns, and nothing of the tab strip, which starts closer than that.
    static let reachOverTerminal: CGFloat = 16

    /// `distance` from the line, positive on the terminal's side.
    static func accepts(distance: CGFloat, isBesideTabStrip: Bool) -> Bool {
        if distance > 0 {
            return !isBesideTabStrip && distance <= reachOverTerminal
        }
        return distance >= -reachOverSidebar
    }

    /// Whether a finger that went from `start` to `point` drags the line rather than scrolls what is beside it.
    static func isAcross(from start: CGPoint, to point: CGPoint) -> Bool {
        abs(point.x - start.x) > abs(point.y - start.y)
    }

    /// `translation` counts from where the finger went down, so that the line is under it all the way, past an end and
    /// back included.
    static func width(start: CGFloat, translation: CGFloat, isRightToLeft: Bool) -> CGFloat {
        let width = start + (isRightToLeft ? -translation : translation)
        return min(max(width, widthRange.lowerBound), widthRange.upperBound)
    }
}
