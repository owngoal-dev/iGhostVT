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
        /// The status bar runs across the top of this window rather than down a side of it or over a corner.
        var statusBarCrossesTop: Bool
        /// A phone with a bottom safe area.
        var hasHomeIndicator: Bool
        /// How far iPadOS 26's window buttons reach below the top safe area.
        var windowControlsTop: CGFloat
    }

    enum TabPlacement: Equatable {
        case bottomBar
        case topStrip
        case sideStrip(onLeft: Bool)
    }

    var placement: TabPlacement
    /// The room every terminal shares; `gridInsets` then takes from it by each terminal's own cell height.
    var terminalArea: CGRect
    /// The terminal column from the top of the window to the bottom, which a status card dims.
    var column: CGRect
    /// From the top of the window to the bottom. Nil while closed.
    var sidebar: CGRect?
    /// The bottom safe area the sidebar keeps clear of: none beside a status bar that runs down a side.
    var sidebarSafeBottom: CGFloat
    /// What the last terminal row leaves below it. Nil when `gridInsets` has nothing to take.
    var bottomGap: CGFloat?
    /// `bottomGap` for the sidebar's foot, which stays where it is under a software keyboard.
    var sidebarBottomGap: CGFloat?
    /// How much higher the sidebar's foot stands over a key bar with no keyboard.
    var sidebarFooterLift: CGFloat
    /// How far the keyboard or the key bar reaches above `sidebarSafeBottom`.
    var sidebarListCover: CGFloat
    /// The bottom bar, the top strip or the side strip, as `placement` says.
    var tabBar: CGRect
    /// What the side strip leaves free at its bottom end.
    var sideStripBottomInset: CGFloat
    var findDock: CGRect

    static let sideStripMinimumDifference: CGFloat = 56
    static let sideStripMinimumHeight: CGFloat = 400

    static let bottomBarHeight: CGFloat = 52
    static let topStripHeight: CGFloat = 56
    static let findDockHeight: CGFloat = 44

    /// The Home indicator's own height above the edge of the screen, plus the gap the bar leaves over it.
    private static let aboveHomeIndicator: CGFloat = 13 + 8
    private static let sideMargin: CGFloat = 16
    /// What the last row leaves below it when it may run into an unused bottom safe area.
    private static let unusedSafeAreaMargin: CGFloat = 6

    init(_ input: Input) {
        let window = input.windowSize
        let overlap = input.keyboard.overlap
        // The lowest line nothing covers.
        let clearBottom = window.height - input.safeBottom - overlap

        let sideDifference = input.safeLeft - input.safeRight
        let hasUnevenSides = abs(sideDifference) >= Self.sideStripMinimumDifference
        // A status bar that runs down one side leaves the bottom safe area with nothing in it.
        let ignoresSafeBottom = input.isRegular && hasUnevenSides && window.width > window.height
            && input.safeBottom > 0
        sidebarSafeBottom = ignoresSafeBottom ? 0 : input.safeBottom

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
            terminalArea = Self.area(in: column, top: input.safeTop + input.windowControlsTop, bottom: bottom)
            sidebarFooterLift = 0
            sidebarListCover = 0
            sideStripBottomInset = 0
            return
        }

        let top: CGFloat
        if hasUnevenSides, window.height >= Self.sideStripMinimumHeight {
            // The wider side is a place on the device, whichever way the language runs.
            let onLeft = sideDifference > 0
            placement = .sideStrip(onLeft: onLeft)
            tabBar = CGRect(
                x: onLeft ? 0 : window.width - input.safeRight,
                y: 0,
                width: onLeft ? input.safeLeft : input.safeRight,
                height: window.height,
            )
            top = input.safeTop + 8
        } else {
            placement = .topStrip
            tabBar = CGRect(x: column.minX, y: input.safeTop, width: column.width, height: Self.topStripHeight)
            top = tabBar.maxY
        }

        let restingGap: CGFloat? = ignoresSafeBottom ? nil : input.statusBarCrossesTop ? 16 : 8
        let bottom: CGFloat
        if overlap > 0 {
            bottom = clearBottom
        } else if ignoresSafeBottom {
            bottom = window.height - Self.unusedSafeAreaMargin
        } else {
            bottom = window.height - input.safeBottom
            bottomGap = restingGap
        }
        terminalArea = Self.area(in: column, top: top, bottom: bottom)

        sidebarBottomGap = input.keyboard.showsBarOnly ? nil : restingGap
        sidebarListCover = overlap > 0 ? overlap + input.safeBottom - sidebarSafeBottom : 0
        sidebarFooterLift = input.keyboard.showsBarOnly ? sidebarListCover : 0
        sideStripBottomInset = overlap > 0
            ? window.height - clearBottom + 8
            : sidebarSafeBottom + (restingGap ?? 8)

        let findWidth = Self.findWidth(columnWidth: column.width)
        findDock = CGRect(
            x: column.midX - findWidth / 2,
            y: terminalArea.maxY - 12 - Self.findDockHeight,
            width: findWidth,
            height: Self.findDockHeight,
        )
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

    static func findWidth(columnWidth: CGFloat) -> CGFloat {
        let preferred = min(max(columnWidth * 0.6, 560), 840)
        return max(0, min(preferred, columnWidth - 2 * sideMargin))
    }

    /// Ghostty's default 2 pt window padding in pixels (96 dpi off macOS, floored).
    private static func ghosttyPaddingPixels(scale: CGFloat) -> CGFloat {
        (2 * scale * 96 / 72).rounded(.down)
    }
}
