//
//  OverviewGrid.swift
//  iGhostVT
//

import Foundation

/// The columns of the tab overview.
enum OverviewGrid {
    /// As many columns as fit at `minimum`, sharing the width evenly up to `maximum` each.
    static func columns(
        width: CGFloat,
        minimum: CGFloat,
        maximum: CGFloat,
        spacing: CGFloat,
    ) -> (count: Int, width: CGFloat) {
        let count = max(1, Int((width + spacing) / (minimum + spacing)))
        let share = (width - CGFloat(count - 1) * spacing) / CGFloat(count)
        return (count, min(maximum, max(0, share)))
    }
}

/// The sidebar from the top of its window down: a header, the tab rows with New Tab after the last of them, and the
/// settings button. New Tab waits at the bottom of the list once the rows no longer fit, so it can always be reached.
struct SidebarLayout: Equatable {
    struct Input: Equatable {
        var height: CGFloat = 0
        /// Safe area above the header.
        var top: CGFloat = 0
        var safeBottom: CGFloat = 0
        /// From the bottom of the settings glyph to the safe area; nil leaves a fixed margin under the whole button.
        var bottomGap: CGFloat?
        /// How much higher the settings button sits over an accessory bar.
        var footerLift: CGFloat = 0
        /// How far the keyboard or its accessory bar reaches above the safe area.
        var listCover: CGFloat = 0
        var headerHeight: CGFloat = 0
        var glyphHeight: CGFloat = 0
        var newTabHeight: CGFloat = 0
        /// All rows together, each with half the spacing above it and half below.
        var rowsHeight: CGFloat = 0
        /// The list's content offset.
        var scrolled: CGFloat = 0
    }

    static let buttonSide: CGFloat = 40
    static let listPadding: CGFloat = 12
    static let rowSpacing: CGFloat = 2
    private static let footerPadding: CGFloat = 8

    /// Empty content above the first row.
    static let listHeaderHeight = listPadding - rowSpacing / 2

    /// The row a tab held at `y` in the list's content is to take. It changes as the finger goes from one row onto the
    /// next, not at a row's middle, and above the first row or below the last it is that one.
    static func row(at y: CGFloat, rowHeight: CGFloat, count: Int) -> Int {
        max(0, min(count - 1, Int(((y - listHeaderHeight) / rowHeight).rounded(.down))))
    }

    var listTop: CGFloat
    var listBottom: CGFloat
    /// How much of the list's bottom is covered.
    var listBottomInset: CGFloat
    /// The list's content under its last row, all of what is left to see and never less than New Tab needs.
    var listFooterHeight: CGFloat
    /// Right after the last row, wherever that is: anywhere else it would cover some.
    var newTabTop: CGFloat
    var settingsCenter: CGFloat

    init(_ input: Input) {
        let settingsHeight = input.bottomGap == nil ? Self.buttonSide : input.glyphHeight
        let settingsBottom = input.height - input.safeBottom - input.footerLift
            - (input.bottomGap ?? Self.footerPadding)
        settingsCenter = settingsBottom - settingsHeight / 2
        listTop = input.top + input.headerHeight
        listBottom = max(listTop, settingsBottom - settingsHeight - Self.footerPadding)

        let uncoveredBottom = max(listTop, min(listBottom, input.height - input.safeBottom - input.listCover))
        let newTabRoom = input.newTabHeight + Self.listPadding
        listBottomInset = listBottom - uncoveredBottom
        listFooterHeight = max(
            Self.rowSpacing / 2 + newTabRoom,
            uncoveredBottom - listTop - Self.listHeaderHeight - input.rowsHeight,
        )
        let rowsEnd = listTop + Self.listHeaderHeight + input.rowsHeight - input.scrolled
        newTabTop = rowsEnd + Self.rowSpacing / 2
    }
}
