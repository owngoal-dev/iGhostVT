//
//  PaneLayout.swift
//  iGhostVT
//

import CoreGraphics

/// What the software keyboard or its key bar takes from the bottom of a window.
struct KeyboardCover: Equatable {
    /// The software keyboard is up. Its key bar alone does not count.
    var isVisible = false
    /// How far the cover reaches above the bottom safe area.
    var overlap: CGFloat = 0
    /// `overlap` is that of a key bar docked apart from any keyboard.
    var isUndocked = false

    var showsBarOnly: Bool {
        !isVisible && overlap > 0
    }
}

/// Where the system has room for a bar along the top of a window, from the window's own edges.
struct TopBarInsets: Equatable {
    var top: CGFloat
    var left: CGFloat
    var right: CGFloat
}

/// Where everything in a terminal window goes, worked out from scratch each time.
/// The one place that decides how much room the bottom of the window gives up.
struct PaneLayout: Equatable {
    struct Input: Equatable {
        var windowSize: CGSize
        var safeTop: CGFloat
        var safeLeft: CGFloat
        var safeBottom: CGFloat
        var safeRight: CGFloat
        var isRegular: Bool
        var isRightToLeft: Bool
        /// Nil while the sidebar is closed.
        var sidebarWidth: CGFloat?
        var keyboard: KeyboardCover
        var isFinding: Bool
        /// The status bar runs across the top of this window rather than over a corner of it.
        var statusBarCrossesTop: Bool
        /// A phone with a bottom safe area.
        var hasHomeIndicator: Bool
        /// How far iPadOS 26's window buttons reach below the top safe area.
        var windowControlsTop: CGFloat
        /// What they take of a bar's leading end. With no buttons it is the rounded corner of the screen, for which the
        /// system says 5.5 or 9.5 and goes from one to the other by itself.
        var windowControlsLeading: CGFloat
        /// For a bar as high as the top strip. Nil where the system cannot say.
        var topBar: TopBarInsets?
        /// Nil while no message is being written.
        var composer: ComposerHeight?
    }

    struct ComposerHeight: Equatable {
        /// With one line and nothing attached: the terminal makes room for this much and no more, or each new line of
        /// a message would resize it.
        var resting: CGFloat
        var current: CGFloat
    }

    enum TabPlacement: Equatable {
        case bottomBar
        case topStrip
    }

    var placement: TabPlacement
    /// The room every terminal shares; `gridInsets` then takes from it by each terminal's own cell height.
    var terminalArea: CGRect
    /// The terminal column from the top of the window to the bottom, which a status card dims.
    var column: CGRect
    /// From the top of the window to the bottom. Nil while closed.
    var sidebar: CGRect?
    /// What the last terminal row leaves below it. Nil when `gridInsets` has nothing to take.
    var bottomGap: CGFloat?
    /// `bottomGap` for the sidebar's foot, which stays where it is under a software keyboard.
    var sidebarBottomGap: CGFloat?
    /// How much higher the sidebar's foot stands over a key bar with no keyboard.
    var sidebarFooterLift: CGFloat
    /// How far the keyboard or the key bar reaches above the bottom safe area.
    var sidebarListCover: CGFloat
    /// The bottom bar or the top strip, as `placement` says.
    var tabBar: CGRect
    /// Where the sidebar's header starts, in one row with the top strip.
    var sidebarTop: CGFloat
    /// What the top strip, or the sidebar's header while that is open, leaves free at its leading end.
    var leadingInset: CGFloat
    var findDock: CGRect
    /// Nil while closed.
    var composer: CGRect?

    static let bottomBarHeight: CGFloat = 52
    static let topStripHeight: CGFloat = 56
    static let findDockHeight: CGFloat = 44
    /// What the top strip leaves free around its controls.
    static let topStripMargin: CGFloat = 8
    /// The least a status bar in a corner is taken to need: what Safari leaves it.
    private static let cornerStatusBarWidth: CGFloat = 134

    /// The Home indicator's own height above the edge of the screen, plus the gap the bar leaves over it.
    private static let aboveHomeIndicator: CGFloat = 13 + 8
    private static let sideMargin: CGFloat = 16
    private static let composerMargin: CGFloat = 8

    init(_ input: Input) {
        let window = input.windowSize
        let overlap = input.keyboard.overlap
        // The lowest line nothing covers.
        let clearBottom = window.height - input.safeBottom - overlap

        let left = input.safeLeft
        let right = max(left, window.width - input.safeRight)
        var columnLeft = left
        var columnRight = right
        if input.isRegular, let width = input.sidebarWidth {
            let width = min(width, right - left)
            if input.isRightToLeft {
                columnRight = right - width
            } else {
                columnLeft = left + width
            }
            sidebar = CGRect(
                x: input.isRightToLeft ? right - width : left,
                y: 0,
                width: width,
                height: window.height,
            )
        }
        column = CGRect(x: columnLeft, y: 0, width: columnRight - columnLeft, height: window.height)

        guard input.isRegular else {
            placement = .bottomBar
            // Clear of the Home indicator only: a bar that kept the whole safe area would cost the grid a row.
            let restingMargin = max(4, Self.sideMargin - input.safeBottom)
            let barBottom = if input.keyboard.showsBarOnly {
                clearBottom - restingMargin
            } else if input.hasHomeIndicator {
                window.height - Self.aboveHomeIndicator
            } else {
                window.height - input.safeBottom - restingMargin
            }
            // The bar stays where it is under a software keyboard, so it is there when the keyboard goes.
            tabBar = CGRect(
                x: columnLeft,
                y: barBottom - Self.bottomBarHeight,
                width: column.width,
                height: Self.bottomBarHeight,
            )
            let findMargin: CGFloat = if input.keyboard.isVisible, overlap > 0 {
                8
            } else if overlap > 0 {
                4
            } else {
                restingMargin
            }
            findDock = CGRect(
                x: columnLeft + Self.sideMargin,
                y: clearBottom - findMargin - Self.findDockHeight,
                width: max(0, column.width - 2 * Self.sideMargin),
                height: Self.findDockHeight,
            )
            var bottom = min(tabBar.minY, clearBottom)
            if input.isFinding {
                bottom = min(bottom, findDock.minY - 8)
            }
            if let composer = input.composer {
                // Over the bar while no keyboard hides that.
                let foot = bottom - Self.composerMargin
                self.composer = CGRect(
                    x: columnLeft + Self.composerMargin,
                    y: foot - composer.current,
                    width: max(0, column.width - 2 * Self.composerMargin),
                    height: composer.current,
                )
                bottom = foot - composer.resting - Self.composerMargin
            }
            terminalArea = Self.area(in: column, top: input.safeTop + input.windowControlsTop, bottom: bottom)
            sidebarFooterLift = 0
            sidebarListCover = 0
            sidebarTop = input.safeTop
            leadingInset = 0
            return
        }

        placement = .topStrip
        let beside = Self.besideStatusBar(input)
        if let beside {
            // By its controls, not by the margin around them.
            let start = max(columnLeft, beside.left - Self.topStripMargin)
            let end = min(columnRight, window.width - beside.right + Self.topStripMargin)
            tabBar = CGRect(x: start, y: beside.top, width: max(0, end - start), height: Self.topStripHeight)
            let leading = input.isRightToLeft ? beside.right : beside.left
            leadingInset = sidebar == nil ? 0 : max(0, leading - Self.topStripMargin)
        } else {
            tabBar = CGRect(x: columnLeft, y: input.safeTop, width: column.width, height: Self.topStripHeight)
            // The strip is under the safe area, so what does not reach below that is not in its way.
            leadingInset = input.windowControlsTop > 0 ? input.windowControlsLeading : 0
        }
        sidebarTop = tabBar.minY
        var bottom = clearBottom
        if let composer = input.composer {
            let width = Self.findWidth(columnWidth: column.width)
            let foot = clearBottom - Self.composerMargin
            self.composer = CGRect(
                x: column.midX - width / 2,
                y: foot - composer.current,
                width: width,
                height: composer.current,
            )
            bottom = foot - composer.resting
        }
        terminalArea = Self.area(in: column, top: max(input.safeTop, tabBar.maxY), bottom: bottom)

        let restingGap: CGFloat = input.statusBarCrossesTop && beside == nil ? 16 : 8
        bottomGap = overlap > 0 ? nil : restingGap
        sidebarBottomGap = input.keyboard.showsBarOnly ? nil : restingGap
        sidebarListCover = overlap
        sidebarFooterLift = input.keyboard.showsBarOnly ? overlap : 0

        let findWidth = Self.findWidth(columnWidth: column.width)
        findDock = CGRect(
            x: column.midX - findWidth / 2,
            y: terminalArea.maxY - 12 - Self.findDockHeight,
            width: findWidth,
            height: Self.findDockHeight,
        )
    }

    /// An unfolded Duo's status bar keeps to one corner, and the rest of its row is free for the strip. Nil everywhere
    /// else: the strip then goes under the safe area.
    private static func besideStatusBar(_ input: Input) -> TopBarInsets? {
        guard var bar = input.topBar, bar.left != bar.right, bar.top + topStripHeight <= input.safeTop else {
            return nil
        }
        if bar.right > bar.left {
            bar.right = max(bar.right, cornerStatusBarWidth)
        } else {
            bar.left = max(bar.left, cornerStatusBarWidth)
        }
        return bar.left + bar.right <= input.windowSize.width / 2 ? bar : nil
    }

    private static func area(in column: CGRect, top: CGFloat, bottom: CGFloat) -> CGRect {
        CGRect(x: column.minX, y: top, width: column.width, height: max(0, bottom - top))
    }

    /// Moves what does not fill a row above the first one, so the last row always ends `gap` above the bottom.
    /// Subtracts 1 px from it so rounding never costs the grid a row.
    static func gridInsets(
        height: CGFloat,
        gap: CGFloat?,
        scale: CGFloat,
        cellHeightPixels: UInt32,
        overridesRowPadding: Bool,
    ) -> (top: CGFloat, bottom: CGFloat) {
        guard let gap else { return (0, 0) }
        guard cellHeightPixels > 0, scale > 0, !overridesRowPadding else { return (0, gap) }
        let padding = ghosttyPaddingPixels(scale: scale)
        let bottom = max(0, (gap * scale).rounded() - padding)
        let rows = (height * scale).rounded(.down) - bottom - 2 * padding
        let cell = CGFloat(cellHeightPixels)
        guard rows > cell else { return (0, bottom / scale) }
        let leftover = rows.truncatingRemainder(dividingBy: cell)
        return (max(0, leftover - 1) / scale, bottom / scale)
    }

    /// How many rows a terminal `height` points tall is expected to hold.
    static func rows(height: CGFloat, scale: CGFloat, cellHeightPixels: UInt32) -> Int {
        guard cellHeightPixels > 0, scale > 0 else { return 0 }
        let grid = (height * scale).rounded(.down) - 2 * ghosttyPaddingPixels(scale: scale)
        return max(0, Int(grid / CGFloat(cellHeightPixels)))
    }

    /// Distance in points from the grid's right edge to the terminal's right edge.
    static func gridTrailing(
        widthPixels: UInt32,
        columns: UInt16,
        cellWidthPixels: UInt32,
        scale: CGFloat,
        overridesColumnPadding: Bool,
    ) -> CGFloat {
        guard columns > 0, cellWidthPixels > 0, scale > 0, !overridesColumnPadding else { return 0 }
        let grid = ghosttyPaddingPixels(scale: scale) + CGFloat(columns) * CGFloat(cellWidthPixels)
        return max(0, CGFloat(widthPixels) - grid) / scale
    }

    static func composerWidth(columnWidth: CGFloat, isRegular: Bool) -> CGFloat {
        isRegular ? findWidth(columnWidth: columnWidth) : max(0, columnWidth - 2 * composerMargin)
    }

    static func findWidth(columnWidth: CGFloat) -> CGFloat {
        let preferred = min(max(columnWidth * 0.6, 560), 840)
        return max(0, min(preferred, columnWidth - 2 * sideMargin))
    }

    /// Ghostty's default 2 pt window padding in pixels (96 dpi off macOS, floored).
    private static func ghosttyPaddingPixels(scale: CGFloat) -> CGFloat {
        (2 * scale * 96 / 72).rounded(.down)
    }
}
