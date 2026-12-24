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

    /// Always counted from the width the drag began at, so going past an end and back stays under the finger.
    static func width(start: CGFloat, translation: CGFloat, isRightToLeft: Bool) -> CGFloat {
        let width = start + (isRightToLeft ? -translation : translation)
        return min(max(width, widthRange.lowerBound), widthRange.upperBound)
    }
}
