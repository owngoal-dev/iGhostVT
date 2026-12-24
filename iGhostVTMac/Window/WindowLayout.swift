//
//  WindowLayout.swift
//  iGhostVT
//

import CoreGraphics

/// Where the parts of a window go. The sidebar is placed as if open even while it is closed: that is where it slides
/// out from.
struct WindowLayout: Equatable {
    private static let findWidth: ClosedRange<CGFloat> = 431 ... 647

    let sidebar: CGRect
    /// Where it meets the terminals.
    let sidebarEdge: CGFloat
    let strip: CGRect
    let panes: CGRect
    let findDock: CGRect

    init(
        size: CGSize,
        stripHeight: CGFloat,
        findHeight: CGFloat,
        sidebarWidth: CGFloat,
        showsSidebar: Bool,
        isRightToLeft: Bool,
    ) {
        let taken = showsSidebar ? sidebarWidth : 0
        let column = CGRect(x: isRightToLeft ? 0 : taken, y: 0, width: max(0, size.width - taken), height: size.height)
        sidebar = CGRect(
            x: isRightToLeft ? size.width - sidebarWidth : 0,
            y: 0,
            width: sidebarWidth,
            height: size.height,
        )
        sidebarEdge = isRightToLeft ? sidebar.minX : sidebar.maxX
        strip = CGRect(x: column.minX, y: 0, width: column.width, height: stripHeight)
        panes = CGRect(
            x: column.minX,
            y: strip.maxY,
            width: column.width,
            height: max(0, size.height - strip.maxY),
        )
        let wanted = min(max(column.width * 0.6, Self.findWidth.lowerBound), Self.findWidth.upperBound)
        let width = max(0, min(wanted, column.width - 2 * DS.Padding.l)).rounded()
        findDock = CGRect(
            x: (column.midX - width / 2).rounded(),
            y: size.height - DS.Padding.m - findHeight,
            width: width,
            height: findHeight,
        )
    }
}
