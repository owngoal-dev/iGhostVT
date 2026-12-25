import Foundation

/// The Mac window (iGhostVTMac/Window/WindowLayout.swift).
func windowLayoutTests() {
    print("window-layout: a Mac window")
    func layout(
        width: CGFloat = 908,
        height: CGFloat = 600,
        showsSidebar: Bool = false,
        isRightToLeft: Bool = false,
    ) -> WindowLayout {
        WindowLayout(
            size: CGSize(width: width, height: height),
            stripHeight: 43,
            findHeight: 34,
            sidebarWidth: 231,
            showsSidebar: showsSidebar,
            isRightToLeft: isRightToLeft,
        )
    }
    let closed = layout(), open = layout(showsSidebar: true)
    check(closed.panes, CGRect(x: 0, y: 43, width: 908, height: 557), "the terminals fill what the strip leaves")
    check(closed.strip, CGRect(x: 0, y: 0, width: 908, height: 43), "the strip is as wide as the window")
    check(closed.sidebar, open.sidebar, "a closed sidebar waits where it opens")
    check(open.panes, CGRect(x: 231, y: 43, width: 677, height: 557), "an open one takes its width from the terminals")
    check(open.strip.minX, open.sidebarEdge, "the strip begins at its edge")

    let mirrored = layout(showsSidebar: true, isRightToLeft: true)
    check(mirrored.sidebar, CGRect(x: 677, y: 0, width: 231, height: 600), "right to left it is on the right")
    check(mirrored.sidebarEdge, 677, "with its edge on the left")
    check(mirrored.panes, CGRect(x: 0, y: 43, width: 677, height: 557), "and the terminals on the left")

    check(closed.findDock, CGRect(x: 182, y: 557, width: 545, height: 34), "Find takes six tenths, centered")
    check(open.findDock.midX, 569.5, "of the terminals, not of the window")
    check(layout(width: 700).findDock.width, 431, "no narrower than 431")
    check(layout(width: 1400).findDock.width, 647, "no wider than 647")
    check(layout(width: 420).findDock.width, 396, "and never wider than the terminals")
    check(layout(width: 200, height: 30, showsSidebar: true).panes.size, .zero, "a sliver has no terminal")
}
