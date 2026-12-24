import CoreGraphics
import Foundation

/// Which touches move the sidebar's edge, and where it stops
/// (iGhostVT/Backend/Presentation/Rules/SidebarDividerRules.swift).
func sidebarDividerTests() {
    print("sidebar-divider: where a drag may begin")
    func accepts(_ distance: CGFloat, strip: Bool = false) -> Bool {
        SidebarDividerRules.accepts(distance: distance, isBesideTabStrip: strip)
    }
    for distance in [CGFloat(-20), -15, -4, -0.5, 0, 5, 12, 16] {
        check(accepts(distance), true, "\(distance) from the line moves it")
    }
    for distance in [CGFloat(-20.5), -24, -40, 16.5, 24] {
        check(accepts(distance), false, "\(distance) from the line is someone else's")
    }
    check(accepts(0.5, strip: true), false, "beside the tab strip nothing right of the line moves it")
    check(accepts(12, strip: true), false, "nor further in")
    check(accepts(-12, strip: true), true, "left of the line the strip's height makes no difference")
    check(accepts(0, strip: true), true, "nor on the line")

    print("sidebar-divider: how wide it gets")
    func width(_ translation: CGFloat, from start: CGFloat = 320, rightToLeft: Bool = false) -> CGFloat {
        SidebarDividerRules.width(start: start, translation: translation, isRightToLeft: rightToLeft)
    }
    check(width(80), 400, "right widens")
    check(width(-60), 260, "left narrows")
    check(width(200), 420, "no wider than 420")
    check(width(-150), 240, "no narrower than 240")
    check(width(80, rightToLeft: true), 240, "right to left it is the other way round")
    check(width(-80, rightToLeft: true), 400, "and left widens")
    check([width(300), width(90)], [420, 410], "past the end and back, the line is under the finger again")
}
