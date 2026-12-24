import Foundation

func overviewGridTests() {
    print("overview-grid: columns")
    func columns(_ width: CGFloat) -> (count: Int, width: CGFloat) {
        OverviewGrid.columns(width: width, minimum: 160, maximum: 280, spacing: 14)
    }
    // Widths are the window's less 16 on either side.
    check(columns(375 - 32).count, 2, "a 375 pt phone shows two cards a row")
    check(columns(375 - 32).width, 164.5, "they share its width")
    check(columns(320 - 32).count, 1, "a 320 pt window shows one")
    check(columns(320 - 32).width, 280, "no wider than the maximum")
    check(columns(440 - 32).width, 197, "a large phone has two of 197")
    check(columns(334).count, 2, "two fit at exactly their minimum")
    check(columns(334).width, 160, "and get exactly that")
    check(columns(333).count, 1, "a point less holds one")
    check(columns(820 - 32).count, 4, "a portrait iPad shows four")
    check(columns(120).count, 1, "a sliver still has a column")
    check(columns(120).width, 120, "as wide as the sliver")
    check(columns(-10).width, 0, "never a negative width")
    for width in stride(from: CGFloat(160), through: 1400, by: 7) {
        let grid = columns(width)
        let used = CGFloat(grid.count) * grid.width + CGFloat(grid.count - 1) * 14
        if used > width + 0.001 {
            check(used, width, "the columns fit in \(width)")
        }
    }

    print("sidebar-layout: New Tab")
    func layout(
        rows: Int,
        scrolled: CGFloat = 0,
        height: CGFloat = 440,
        _ change: (inout SidebarLayout.Input) -> Void = { _ in },
    ) -> SidebarLayout {
        var input = SidebarLayout.Input(
            height: height,
            headerHeight: 56,
            glyphHeight: 20,
            newTabHeight: 42,
            rowsHeight: CGFloat(rows) * 52,
            scrolled: scrolled,
        )
        change(&input)
        return SidebarLayout(input)
    }

    let few = layout(rows: 3)
    check(few.listTop, 56, "the list starts under the header")
    check(few.newTabTop, 56 + 12 + 3 * 52, "New Tab follows the last of a few rows")
    check(layout(rows: 0).newTabTop, 56 + 12, "alone, New Tab takes the first row's place")
    check(layout(rows: 3, scrolled: -30).newTabTop, few.newTabTop + 30, "it moves with a list pulled past its top")

    let many = layout(rows: 30)
    let pinned = many.listBottom - 12 - 42
    check(many.newTabTop, pinned, "with too many rows New Tab waits at the bottom")
    check(layout(rows: 30, scrolled: 700).newTabTop, pinned, "and stays there while they scroll")
    let end = 11 + 30 * 52 + many.listFooterHeight + many.listBottomInset - (many.listBottom - many.listTop)
    check(layout(rows: 30, scrolled: end).newTabTop, pinned, "at the end of the list it sits right after the last row")
    check(layout(rows: 30, scrolled: end + 20).newTabTop, pinned - 20, "and follows it past the end")

    print("sidebar-layout: under the last row")
    check(many.listFooterHeight, 1 + 42 + 12, "scrolled to the end, the last row leaves room for New Tab")
    check(few.listFooterHeight, few.listBottom - few.listTop - 11 - 3 * 52, "a few rows are followed by the rest of the list")
    let covered = layout(rows: 3) { $0.listCover = 100 }
    check(covered.listFooterHeight, 340 - 56 - 11 - 3 * 52, "down to what covers it")
    check(covered.listFooterHeight + covered.listBottomInset, few.listFooterHeight, "so that they never scroll")

    print("sidebar-layout: the row a held tab takes")
    func row(_ y: CGFloat, of count: Int = 4) -> Int { SidebarLayout.row(at: y, rowHeight: 52, count: count) }
    for target in 0 ..< 4 {
        let middle = 11 + CGFloat(target) * 52 + 26
        for offset in [-26, -14, 0, 14, 25.9] as [CGFloat] {
            check(row(middle + offset), target, "row \(target + 1), \(offset) from its middle")
        }
    }
    check(row(3), 0, "above the first row it is the first")
    check(row(-40), 0, "also when pulled past the top")
    check(row(11 + 4 * 52 + 1), 3, "below the last row it is the last")
    check(row(900), 3, "however far")
    check(row(40, of: 1), 0, "one row has one place")

    print("sidebar-layout: settings button")
    let plain = layout(rows: 3)
    check(plain.settingsCenter, 440 - 8 - 20, "without a gap the button's own edge keeps 8")
    let gapped = layout(rows: 3) { $0.bottomGap = 16; $0.safeBottom = 20 }
    check(gapped.settingsCenter + 10, 440 - 20 - 16, "with one the glyph's edge keeps it")
    check(gapped.listBottom, 440 - 20 - 16 - 20 - 8, "and the list ends 8 above the glyph")

    print("sidebar-layout: keyboard")
    let lifted = layout(rows: 30) { $0.footerLift = 69; $0.listCover = 69 }
    check(lifted.settingsCenter, plain.settingsCenter - 69, "an accessory bar lifts the button over it")
    check(lifted.newTabTop, pinned - 69, "New Tab with it")
    check(lifted.listTop, plain.listTop, "the list keeps its top")
    let keyboard = layout(rows: 30) { $0.listCover = 200 }
    check(keyboard.settingsCenter, plain.settingsCenter, "a keyboard covers the button where it is")
    check(keyboard.listBottom, many.listBottom, "the list keeps its size under it")
    check(keyboard.newTabTop + 42 + 12, 240, "New Tab waits above the keyboard")
    check(keyboard.listBottomInset, many.listBottom - 240, "and the last row scrolls above both")
    check(layout(rows: 3) { $0.listCover = 200 }.newTabTop, 186, "a few rows give way as well")
    check(layout(rows: 3) { $0.listCover = 370 }.newTabTop, 56, "but never go over the header")
    let above = layout(rows: 30) { $0.listCover = 200; $0.safeBottom = 20 }
    check(above.newTabTop + 42 + 12, 220, "what covers the list is measured from the safe area")
}
