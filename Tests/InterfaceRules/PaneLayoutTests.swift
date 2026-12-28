import CoreGraphics
import Foundation

/// The room a window gives each of its parts (iGhostVT/Backend/Presentation/Rules/PaneLayout.swift).
func paneLayoutTests() {
    portraitPhoneTests()
    homeButtonPhoneTests()
    landscapePhoneTests()
    fullScreenPadTests()
    composerTests()
    smallPadWindowTests()
    unfoldedDuoTests()
    besideStatusBarTests()
    foldedDuoTests()
    layoutInvariantTests()
    gridInsetTests()
    gridTrailingTests()
    findWidthTests()
}

private let noKeyboard = KeyboardCover()
private func softKeyboard(_ overlap: CGFloat) -> KeyboardCover {
    KeyboardCover(isVisible: true, overlap: overlap)
}

/// A key bar on its own: under a hardware keyboard, or left at the bottom while the keyboard floats.
private func keyBar(_ overlap: CGFloat = 50, floating: Bool = false) -> KeyboardCover {
    KeyboardCover(isVisible: false, overlap: overlap, isUndocked: floating)
}

private func window(
    _ width: CGFloat,
    _ height: CGFloat,
    top: CGFloat = 0,
    left: CGFloat = 0,
    bottom: CGFloat = 0,
    right: CGFloat = 0,
    regular: Bool,
    rightToLeft: Bool = false,
    sidebar: CGFloat? = nil,
    keyboard: KeyboardCover = noKeyboard,
    finding: Bool = false,
    statusBarCrossesTop: Bool = true,
    homeIndicator: Bool = false,
    controlsTop: CGFloat = 0,
    controlsLeading: CGFloat = 0,
    topBar: TopBarInsets? = nil,
) -> PaneLayout.Input {
    PaneLayout.Input(
        windowSize: CGSize(width: width, height: height),
        safeTop: top,
        safeLeft: left,
        safeBottom: bottom,
        safeRight: right,
        isRegular: regular,
        isRightToLeft: rightToLeft,
        sidebarWidth: sidebar,
        keyboard: keyboard,
        isFinding: finding,
        statusBarCrossesTop: statusBarCrossesTop,
        hasHomeIndicator: homeIndicator,
        windowControlsTop: controlsTop,
        windowControlsLeading: controlsLeading,
        topBar: topBar,
    )
}

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

// MARK: - Narrow

private func portraitPhoneTests() {
    print("pane-layout: a phone held upright")
    func phone(_ keyboard: KeyboardCover = noKeyboard, finding: Bool = false) -> PaneLayout {
        PaneLayout(window(
            402, 874, top: 62, bottom: 34, regular: false,
            keyboard: keyboard, finding: finding, homeIndicator: true,
        ))
    }
    let resting = phone()
    check(resting.placement, .bottomBar, "a narrow window has the bottom bar")
    check(resting.tabBar, rect(0, 801, 402, 52), "the bar ends 21 above the edge of the screen")
    check(resting.terminalArea, rect(0, 62, 402, 739), "the terminal runs from the status bar to the bar")
    check(resting.sidebar, nil, "no sidebar")
    check(resting.bottomGap, nil, "the bar's own margin is the gap")

    let typing = phone(softKeyboard(302))
    check(typing.terminalArea.maxY, 874 - 34 - 302, "the terminal ends where the keyboard begins")
    check(typing.tabBar, resting.tabBar, "the bar stays where it was behind the keyboard")

    let bar = phone(keyBar())
    check(bar.tabBar.maxY, 874 - 34 - 50 - 4, "over a key bar the bottom bar stands 4 above it")
    check(bar.terminalArea.maxY, bar.tabBar.minY, "and the terminal ends at the bar")
    check(phone(keyBar(floating: true)).terminalArea, bar.terminalArea, "a floating keyboard leaves only its key bar")

    let finding = phone(finding: true)
    check(finding.findDock, rect(16, 792, 370, 44), "the find bar stands above the safe area")
    check(finding.terminalArea.maxY, 784, "the terminal ends 8 above it")
    let findingTyping = phone(softKeyboard(302), finding: true)
    check(findingTyping.findDock.maxY, 874 - 34 - 302 - 8, "with the keyboard up the find bar stands 8 above it")
    check(findingTyping.terminalArea.maxY, findingTyping.findDock.minY - 8, "and the terminal ends 8 above that")
    let findingBar = phone(keyBar(), finding: true)
    check(findingBar.findDock.maxY, 874 - 34 - 50 - 4, "over a key bar the find bar stands 4 above it")

    let rowPadded = PaneLayout(window(402, 874, top: 62, bottom: 34, regular: false, controlsTop: 20))
    check(rowPadded.terminalArea.minY, 82, "window buttons push a narrow window down")
}

private func homeButtonPhoneTests() {
    print("pane-layout: a phone with a Home button")
    func phone(_ keyboard: KeyboardCover = noKeyboard, finding: Bool = false) -> PaneLayout {
        PaneLayout(window(375, 667, top: 20, regular: false, keyboard: keyboard, finding: finding))
    }
    check(phone().tabBar.maxY, 651, "without a safe area the bar keeps 16 from the edge")
    check(phone().terminalArea, rect(0, 20, 375, 579), "the terminal ends at the bar")
    check(phone(softKeyboard(260)).terminalArea.maxY, 407, "the terminal ends where the keyboard begins")
    check(phone(keyBar()).tabBar.maxY, 667 - 50 - 16, "over a key bar the bar keeps its 16")
    check(phone(keyBar(), finding: true).findDock.maxY, 667 - 50 - 4, "the find bar keeps 4 there")
    check(phone(finding: true).findDock.maxY, 651, "with nothing up the find bar keeps 16")
    check(phone(keyBar(floating: true)).tabBar, phone(keyBar()).tabBar, "a floating keyboard leaves only its key bar")
}

// MARK: - Wide

private func landscapePhoneTests() {
    print("pane-layout: a large phone on its side")
    func phone(
        _ keyboard: KeyboardCover = noKeyboard,
        sidebar: CGFloat? = nil,
        rightToLeft: Bool = false,
    ) -> PaneLayout {
        PaneLayout(window(
            956, 440, left: 62, bottom: 21, right: 62, regular: true, rightToLeft: rightToLeft,
            sidebar: sidebar, keyboard: keyboard, statusBarCrossesTop: false, homeIndicator: true,
        ))
    }
    let resting = phone()
    check(resting.placement, .topStrip, "a wide window has the strip on top")
    check(resting.terminalArea, rect(62, 56, 832, 363), "the terminal keeps the bottom safe area")
    check(resting.bottomGap, 8, "with 8 below the last row where no status bar crosses the top")
    check(resting.tabBar, rect(62, 0, 832, 56), "the strip spans the terminal")

    let open = phone(sidebar: 300)
    check(open.sidebar, rect(62, 0, 300, 440), "the sidebar starts past the notch")
    check(open.terminalArea, rect(362, 56, 532, 363), "the terminal takes the rest")
    let mirrored = phone(sidebar: 300, rightToLeft: true)
    check(mirrored.sidebar, rect(594, 0, 300, 440), "right to left the sidebar is on the right")
    check(mirrored.terminalArea, rect(62, 56, 532, 363), "and the terminal on the left")

    let typing = phone(softKeyboard(200), sidebar: 300)
    check(typing.terminalArea.maxY, 440 - 21 - 200, "the terminal ends where the keyboard begins")
    check(typing.bottomGap, nil, "with no gap under the last row")
    check(typing.sidebar, open.sidebar, "the sidebar keeps its height")
    check(typing.sidebarBottomGap, open.sidebarBottomGap, "and its foot does not move")
    check(typing.sidebarFooterLift, 0, "nor rises")
    check(typing.sidebarListCover, 200, "its list gets the room instead")
    let bar = phone(keyBar(), sidebar: 300)
    check(bar.terminalArea.maxY, 440 - 21 - 50, "the terminal ends at the key bar")
    check(bar.sidebarFooterLift, 50, "a key bar lifts the sidebar's foot over it")
    check(phone(keyBar(floating: true)).terminalArea, phone(keyBar()).terminalArea, "floating: the same")
}

private func fullScreenPadTests() {
    print("pane-layout: an iPad in full screen")
    func pad(_ keyboard: KeyboardCover = noKeyboard, sidebar: CGFloat? = 300) -> PaneLayout {
        PaneLayout(window(1180, 820, top: 24, bottom: 20, regular: true, sidebar: sidebar, keyboard: keyboard))
    }
    check(pad().terminalArea, rect(300, 80, 880, 720), "the terminal starts under the strip")
    check(pad().bottomGap, 16, "16 below the last row where the status bar crosses the top")
    check(pad(sidebar: nil).terminalArea, rect(0, 80, 1180, 720), "without a sidebar it takes the width")
    let typing = pad(softKeyboard(400))
    check(typing.terminalArea.maxY, 400, "the terminal ends where the keyboard begins")
    check(typing.findDock.maxY, 388, "the find bar floats 12 above that")
    check(pad(keyBar(35)).terminalArea.maxY, 820 - 20 - 35, "the terminal ends at the key bar")
    check(pad(keyBar(35, floating: true)).terminalArea, pad(keyBar(35)).terminalArea, "floating: only the key bar")
    check(pad().findDock, rect(460, 744, 560, 44), "the find bar is centred in the column")
    var finding = window(1180, 820, top: 24, bottom: 20, regular: true, sidebar: 300)
    finding.isFinding = true
    check(PaneLayout(finding).terminalArea, pad().terminalArea, "and floats, taking nothing from the terminal")

    for corner in [5.5, 9.5] as [CGFloat] {
        for sidebar in [nil, 300] as [CGFloat?] {
            let input = window(1180, 820, top: 32, bottom: 20, regular: true, sidebar: sidebar, controlsLeading: corner)
            check(PaneLayout(input).leadingInset, 0, "a corner of the screen is clear of the strip, said to take \(corner)")
        }
    }
}

private func composerTests() {
    print("pane-layout: the message field")
    func layout(_ current: CGFloat?, regular: Bool = false, keyboard: KeyboardCover = softKeyboard(400)) -> PaneLayout {
        var input = regular
            ? window(1180, 820, top: 24, bottom: 20, regular: true, sidebar: 300, keyboard: keyboard)
            : window(402, 874, top: 62, bottom: 34, regular: false, keyboard: keyboard)
        input.composer = current.map { PaneLayout.ComposerHeight(resting: 100, current: $0) }
        return PaneLayout(input)
    }
    for regular in [false, true] {
        for keyboard in [softKeyboard(400), noKeyboard] {
            let closed = layout(nil, regular: regular, keyboard: keyboard)
            let open = layout(100, regular: regular, keyboard: keyboard)
            let long = layout(220, regular: regular, keyboard: keyboard)
            check(closed.composer == nil, true, "closed, it has no place")
            check(open.terminalArea.maxY <= open.composer!.minY, true, "the terminal ends above it")
            check(open.terminalArea.maxY < closed.terminalArea.maxY, true, "which takes from the terminal")
            check(long.terminalArea, open.terminalArea, "a longer message does not resize the terminal")
            check(long.composer!.maxY, open.composer!.maxY, "and grows upwards")
        }
    }
    let phone = layout(100)
    check(phone.composer!, rect(8, 874 - 34 - 400 - 8 - 100, 386, 100), "8 from the keyboard and both sides")
}

private func smallPadWindowTests() {
    print("pane-layout: a small iPad window")
    func pad(_ keyboard: KeyboardCover = noKeyboard) -> PaneLayout {
        PaneLayout(window(
            375, 600, top: 0, bottom: 20, regular: false,
            keyboard: keyboard, statusBarCrossesTop: false, controlsTop: 44,
        ))
    }
    check(pad().terminalArea.minY, 44, "everything starts under the window's buttons")
    check(pad().tabBar.maxY, 576, "the bar keeps 4 above the safe area")
    check(pad(softKeyboard(240)).terminalArea.maxY, 340, "only what the keyboard covers of this window counts")
    check(pad(keyBar(35)).tabBar.maxY, 600 - 20 - 35 - 4, "the bar stands on the key bar")
    check(pad(keyBar(35, floating: true)).tabBar, pad(keyBar(35)).tabBar, "floating: the same")

    let wide = PaneLayout(window(700, 600, bottom: 20, regular: true, statusBarCrossesTop: false, controlsTop: 44))
    check(wide.tabBar.minY, 0, "a wide window's strip goes beside the buttons, not under them")
    check(wide.bottomGap, 8, "8 below the last row")
    for (top, controlsTop) in [(32, 43), (10, 43)] as [(CGFloat, CGFloat)] {
        let input = window(
            1036, 764, top: top, bottom: 10, regular: true, controlsTop: controlsTop, controlsLeading: 66,
        )
        check(PaneLayout(input).leadingInset, 66, "and starts clear of them, \(top) under the top")
    }
}

/// The numbers are the 27.1 simulator's, with the vertical bar disabled. Safari has its toolbar from 16 to 817 there,
/// in one row with the status bar, and its controls around the same line at 48.
private func duo(
    _ keyboard: KeyboardCover = noKeyboard,
    sidebar: CGFloat? = nil,
    rightToLeft: Bool = false,
    upright: Bool = false,
    topBar: TopBarInsets? = TopBarInsets(top: 20, left: 16, right: 134),
) -> PaneLayout {
    PaneLayout(window(
        upright ? 669 : 951, upright ? 951 : 669, top: 82, bottom: 34, regular: true, rightToLeft: rightToLeft,
        sidebar: sidebar, keyboard: keyboard, homeIndicator: true, controlsLeading: 16, topBar: topBar,
    ))
}

private func unfoldedDuoTests() {
    print("pane-layout: an unfolded Duo")
    let resting = duo()
    check(resting.placement, .topStrip, "the tabs go on top")
    check(resting.tabBar, rect(8, 20, 817, 56), "in one row with the status bar: the controls from 16 to 817")
    check(resting.tabBar.midY, 48, "around the same line as Safari's")
    check(resting.leadingInset, 0, "with nothing more to clear")
    check(resting.terminalArea, rect(0, 82, 951, 553), "the terminal has the whole width, under the status bar")
    check(resting.bottomGap, 8, "8 below the last row, as on any phone on its side")

    let open = duo(sidebar: 300)
    check(open.sidebar, rect(0, 0, 300, 669), "the sidebar is as high as the window")
    check(open.sidebarTop, 20, "its header is in that row too")
    check(open.leadingInset, 8, "and starts clear of the corner")
    check(open.tabBar, rect(300, 20, 525, 56), "the strip has the rest of the row")
    check(open.terminalArea, rect(300, 82, 651, 553), "and the terminal the rest of the window")

    let typing = duo(softKeyboard(300))
    check(typing.tabBar, resting.tabBar, "a keyboard leaves the tabs and buttons where they are")
    check(typing.terminalArea, rect(0, 82, 951, 253), "the terminal ends where it begins")
    check(duo(keyBar()).tabBar, resting.tabBar, "so does a key bar")

    let upright = duo(upright: true)
    check(upright.tabBar, rect(8, 20, 535, 56), "held upright it is the same row")
    check(upright.terminalArea, rect(0, 82, 669, 835), "over the same width")

    let mirrored = duo(sidebar: 300, rightToLeft: true)
    check(mirrored.tabBar, rect(8, 20, 643, 56), "right to left the strip ends at the sidebar")
    check(mirrored.leadingInset, 126, "whose header then clears the status bar")
}

private func besideStatusBarTests() {
    print("pane-layout: beside the status bar")
    let below = duo(topBar: nil)
    check(below.tabBar, rect(0, 82, 951, 56), "where the system cannot say, the strip goes under the status bar")
    check(below.leadingInset, 0, "where the corner is out of its way")
    check(below.terminalArea.minY, 138, "and the terminal under the strip")
    check(below.bottomGap, 16, "with the room below it that goes with a status bar across the top")

    let wider = duo(topBar: TopBarInsets(top: 20, left: 16, right: 180))
    check(wider.tabBar, rect(8, 20, 771, 56), "more in the status bar: the strip gives way")
    check(wider.terminalArea, duo().terminalArea, "and the terminal keeps its size")
    let narrower = duo(topBar: TopBarInsets(top: 20, left: 16, right: 90))
    check(narrower.tabBar, duo().tabBar, "less than Safari leaves it is not believed")
    let left = duo(topBar: TopBarInsets(top: 20, left: 134, right: 16))
    check(left.tabBar, rect(126, 20, 817, 56), "a status bar in the left corner is cleared on that side")

    let across = duo(topBar: TopBarInsets(top: 20, left: 16, right: 500))
    check(across.tabBar, below.tabBar, "one that takes half the row has it to itself")
    let low = duo(topBar: TopBarInsets(top: 82, left: 16, right: 16))
    check(low.tabBar, below.tabBar, "with room only under it, the strip goes under it")

    // The answers these would get, were they asked: none has a status bar in a corner.
    let sideways = window(
        956, 440, left: 62, bottom: 21, right: 62, regular: true, statusBarCrossesTop: false, homeIndicator: true,
    )
    let pad = window(1180, 820, top: 24, bottom: 20, regular: true, sidebar: 300)
    let phone = window(402, 874, top: 62, bottom: 34, regular: false, homeIndicator: true)
    for (name, input) in [("a large phone on its side", sideways), ("an iPad", pad), ("a phone", phone)] {
        for bar in [TopBarInsets(top: 0, left: 16, right: 16), TopBarInsets(top: 20, left: 16, right: 134)] {
            var asked = input
            asked.topBar = bar
            check(PaneLayout(asked), PaneLayout(input), "\(name) stays as it is")
        }
    }
}

private func foldedDuoTests() {
    print("pane-layout: a folded Duo")
    func duo(_ keyboard: KeyboardCover = noKeyboard) -> PaneLayout {
        PaneLayout(window(
            475, 660, top: 50, bottom: 21, regular: false, keyboard: keyboard, homeIndicator: true,
        ))
    }
    check(duo().placement, .bottomBar, "folded it is a phone")
    check(duo().tabBar.maxY, 639, "with the bar 21 above the edge")
    check(duo(softKeyboard(280)).terminalArea.maxY, 660 - 21 - 280, "the terminal ends where the keyboard begins")
    check(duo(keyBar()).tabBar.maxY, 660 - 21 - 50 - 4, "the bar stands on the key bar")
    check(duo(keyBar(floating: true)).tabBar, duo(keyBar()).tabBar, "floating: the same")
}

private func layoutInvariantTests() {
    print("pane-layout: every window")
    var misplaced: [String] = []
    let sizes = [CGSize(width: 320, height: 200), CGSize(width: 375, height: 667), CGSize(width: 1366, height: 1024)]
    for size in sizes {
        for cover in [noKeyboard, softKeyboard(150), softKeyboard(600), keyBar(), keyBar(floating: true)] {
            for regular in [true, false] {
                for finding in [true, false] {
                    for sidebar in [nil, CGFloat(240), 420] {
                        let layout = PaneLayout(window(
                            size.width, size.height, top: 24, bottom: 20, regular: regular, sidebar: sidebar,
                            keyboard: cover, finding: finding,
                        ))
                        let area = layout.terminalArea
                        let isInside = area.width >= 0 && area.height >= 0 && area.minX >= 0
                            && area.maxX <= size.width && layout.findDock.width >= 0
                        let clearsKeyboard = area.height == 0 || area.maxY <= size.height - 20 - cover.overlap
                        if !isInside || !clearsKeyboard {
                            misplaced.append("\(size) regular \(regular) finding \(finding) cover \(cover.overlap)")
                        }
                    }
                }
            }
        }
    }
    check(misplaced, [], "no terminal leaves its window or runs under the keyboard")
}

// MARK: - Inside one terminal

private func gridInsetTests() {
    print("pane-layout: the rows of one terminal")
    func insets(_ height: CGFloat, cell: UInt32, gap: CGFloat? = 16, overrides: Bool = false) -> [CGFloat] {
        let insets = PaneLayout.gridInsets(
            height: height, gap: gap, scale: 2, cellHeightPixels: cell, overridesRowPadding: overrides,
        )
        return [insets.top, insets.bottom]
    }
    // 720 pt at 2x: 1440 px, less 27 below (32 less Ghostty's own 5) and 10 of padding: 1403 px for rows.
    check(insets(720, cell: 34), [4, 13.5], "1403 px is 41 rows of 34 px and 9 over: 8 of them go above")
    check(insets(720, cell: 40), [1, 13.5], "another tab's larger font leaves its own remainder")
    check(insets(720, cell: 23), [0, 13.5], "an exact fit adds nothing")
    check(insets(720, cell: 0), [0, 16], "before the first cell is measured only the gap is taken")
    check(insets(720, cell: 34, overrides: true), [0, 16], "padding the user wrote is left alone")
    check(insets(720, cell: 34, gap: nil), [0, 0], "no gap, nothing taken")
    check(insets(20, cell: 34), [0, 13.5], "less than a row has no remainder")

    var wrong: [String] = []
    for height in stride(from: CGFloat(200), through: 900, by: 0.5) {
        for cell in [UInt32(17), 30, 34, 51] {
            for gap in [CGFloat(8), 16] {
                let found = PaneLayout.gridInsets(
                    height: height, gap: gap, scale: 2, cellHeightPixels: cell, overridesRowPadding: false,
                )
                let whole = PaneLayout.rows(height: height - found.bottom, scale: 2, cellHeightPixels: cell)
                let kept = PaneLayout.rows(
                    height: height - found.top - found.bottom, scale: 2, cellHeightPixels: cell,
                )
                if whole != kept {
                    wrong.append("\(height) pt, cell \(cell), gap \(gap): \(whole) to \(kept)")
                }
            }
        }
    }
    check(wrong, [], "moving the remainder up never costs a row")
}

private func gridTrailingTests() {
    print("pane-layout: right of the grid")
    func trailing(_ width: UInt32, columns: UInt16, cell: UInt32, overrides: Bool = false) -> CGFloat {
        PaneLayout.gridTrailing(
            widthPixels: width, columns: columns, cellWidthPixels: cell, scale: 3, overridesColumnPadding: overrides,
        )
    }
    check(trailing(1206, columns: 49, cell: 24), 22.0 / 3, "what a whole column did not fill")
    check(trailing(1206, columns: 0, cell: 24), 0, "nothing measured yet")
    check(trailing(1206, columns: 49, cell: 24, overrides: true), 0, "padding the user wrote is left alone")
    check(trailing(1000, columns: 49, cell: 24), 0, "never negative while a resize is under way")
}

private func findWidthTests() {
    print("pane-layout: the floating find bar")
    check(PaneLayout.findWidth(columnWidth: 1000), 600, "60% of the column")
    check(PaneLayout.findWidth(columnWidth: 700), 560, "no narrower than 560")
    check(PaneLayout.findWidth(columnWidth: 2000), 840, "no wider than 840")
    check(PaneLayout.findWidth(columnWidth: 500), 468, "in a narrow column 16 stay free at each side")
}
