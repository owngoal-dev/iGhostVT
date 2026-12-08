//
//  BottomEdgeInset.swift
//  iGhostVT
//

import SwiftUI
import UIKit

/// Where the window's bottom content ends: as far above the bottom safe
/// area as the top bar's capsule stands below the status bar, with nothing
/// else stacked on it.
///
/// The bottom safe area is the Home indicator's, and the content keeps out
/// of all of it, as UIKit reports it: UIKit says nothing public about the
/// indicator itself. Above it there was more. On an iPad held sideways
/// (20 pt of safe area; the status bar drawn in the top 24 pt, the capsule
/// 16 below it) the sidebar's gear drew 39 to 45 pt above the bottom edge
/// and the terminal's last row 33 to 47: the gear's 40 pt target stood
/// 8 pt off the safe area with its glyph centred in it, and the terminal
/// left whatever part of a row its grid did not fill between the last row
/// and the safe area. Now the gear's glyph and the last row both end
/// `contentGap` above the safe area, and the part of a row goes above the
/// first row instead (`gridInsets`). The phone layout's bar is its own:
/// on an iPhone it ends 8 pt above the Home indicator, inside the safe
/// area (`HomeIndicator`), as its terminal starts at the top one.
///
/// iPhone Duo's inner display held so the window is wider than tall is
/// the exception. Its status bar and camera stand in a column down one
/// side, and there is no Home indicator, yet the window keeps 34 pt at the
/// bottom (`unusedSafeArea`). Laid out against it, the gear stood 62 pt
/// above the edge and the last row about 45, while the sidebar's title and
/// the capsule sit 28 and 8 pt below the top. There the sidebar layout runs
/// past it instead, the gear centred 28 pt above the edge and the terminal
/// column ending `terminalMargin` above it. The vertical bar is what tells
/// this display apart (iOS 27.1 `verticalBarEdge`): a landscape iPhone,
/// whose Home indicator does sit in its bottom inset, has none, nor has an
/// iPad. The Duo's outer display and its inner display upright have one,
/// but their windows are taller than wide, and they keep the safe area.
///
/// All of it only while no software keyboard or accessory bar is up: the
/// keys, the accessory bar and `KeyboardState.overlap` are measured against
/// the safe area, and the layout under them is the safe area's.
struct BottomEdgeInset: Equatable {
    /// The bottom safe area nothing is drawn in; zero everywhere else.
    var unusedSafeArea: CGFloat = 0
    /// How far above the bottom safe area the bottom content ends; nil
    /// where the layout keeps its own margins: where the safe area goes
    /// unused, and on the Mac, which has neither a status bar nor a Home
    /// indicator.
    var contentGap: CGFloat?

    /// How far the terminal column ends above the bottom edge where the
    /// safe area goes unused. With the `window-padding-y` Ghostty keeps
    /// under the grid, its last row ends 8 pt above the edge at the least,
    /// as far as the title capsule stands below the top, and less than a
    /// row more at the most.
    static let terminalMargin: CGFloat = 6

    /// The capsule stands `DS.Padding.s` below the top of the safe area
    /// (`TabStripBar`). An iPad's status bar takes 32 pt of it and draws in
    /// the top 24, so the capsule stands 16 pt below what is drawn. Where
    /// no status bar crosses the top — a landscape iPhone hides it, the
    /// Duo's runs down one side — it is the capsule's 8 pt below the top.
    static func contentGap(statusBarCrossesTop: Bool) -> CGFloat {
        statusBarCrossesTop ? DS.Padding.l : DS.Padding.s
    }

    static func unusedSafeArea(bottomInset: CGFloat, windowSize: CGSize, hasVerticalBar: Bool) -> CGFloat {
        guard hasVerticalBar, windowSize.width > windowSize.height else { return 0 }
        return max(0, bottomInset)
    }

    /// Where a terminal `height` tall stands so its last row ends `gap`
    /// above the bottom: `bottom` short of it, less the padding Ghostty
    /// keeps under the grid, and `top` down, by what is left under a whole
    /// number of rows, which Ghostty would leave below the last one. A
    /// pixel short of it, so rounding never costs the grid a row. Without a
    /// cell height yet, or where a tab's own lines set the padding, only
    /// `gap` short.
    static func gridInsets(
        height: CGFloat,
        gap: CGFloat,
        cellHeightPixels: UInt32,
        scale: CGFloat,
        customConfiguration: String,
    ) -> (top: CGFloat, bottom: CGFloat) {
        guard cellHeightPixels > 0, scale > 0, !keepsGhosttyPadding(custom: customConfiguration)
        else { return (0, gap) }
        let padding = ghosttyPaddingPixels(scale: scale)
        let bottom = max(0, (gap * scale).rounded() - padding)
        let rows = ((height * scale).rounded(.down) - bottom - 2 * padding)
        let cell = CGFloat(cellHeightPixels)
        guard rows > cell else { return (0, bottom / scale) }
        let leftover = rows.truncatingRemainder(dividingBy: cell)
        return (max(0, leftover - 1) / scale, bottom / scale)
    }

    /// How far short of the terminal's right edge its grid ends, in
    /// points: Ghostty's `window-padding-x` on the left, whole columns,
    /// and what is left of the width (the padding on the right, and the
    /// part of a column the width does not fill) on the right. The phone's
    /// bottom bar ends its own margin short of where the grid ends — the
    /// end of a rule a program draws across the terminal — rather than of
    /// the bare edge past it. Zero without a reported grid, or where a
    /// tab's own lines set the padding, which this does not know.
    static func gridTrailing(
        widthPixels: UInt32,
        columns: UInt16,
        cellWidthPixels: UInt32,
        scale: CGFloat,
        customConfiguration: String,
    ) -> CGFloat {
        guard columns > 0, cellWidthPixels > 0, scale > 0,
              !GhosttyAppConfiguration.customEntries(in: customConfiguration).contains(where: {
                  $0.key == "window-padding-x" || $0.key == "window-padding-balance"
              })
        else { return 0 }
        let grid = ghosttyPaddingPixels(scale: scale) + CGFloat(columns) * CGFloat(cellWidthPixels)
        return max(0, CGFloat(widthPixels) - grid) / scale
    }

    /// Ghostty's `window-padding-y` and `window-padding-x`, which this app
    /// leaves at their 2 pt, in pixels: Ghostty counts points at 96 dpi
    /// off the Mac, and floors, so 5 px at 2×, 8 at 3×.
    private static func ghosttyPaddingPixels(scale: CGFloat) -> CGFloat {
        (2 * scale * 96 / 72).rounded(.down)
    }

    /// The lines that change where Ghostty puts the grid, which
    /// `gridInsets` does not know.
    private static func keepsGhosttyPadding(custom: String) -> Bool {
        GhosttyAppConfiguration.customEntries(in: custom).contains {
            $0.key == "window-padding-y" || $0.key == "window-padding-balance"
        }
    }
}

/// Reports `BottomEdgeInset` for the window it spans, as it joins the
/// window and whenever the window's size, safe area or vertical bar
/// changes — a fold, a turn, Split View.
struct BottomEdgeInsetReader: UIViewRepresentable {
    @Binding var inset: BottomEdgeInset

    func makeUIView(context _: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.onChange = { value in
            // Out of the layout pass that measured it: SwiftUI state
            // written from inside one is a layout loop.
            DispatchQueue.main.async { inset = value }
        }
        return view
    }

    func updateUIView(_: ProbeView, context _: Context) {}

    final class ProbeView: UIView {
        var onChange: ((BottomEdgeInset) -> Void)?
        private var reported: BottomEdgeInset?

        override init(frame: CGRect) {
            super.init(frame: frame)
            #if !targetEnvironment(macCatalyst) && !IGHOSTVT_LEGACY_IOS_SDK
                if #available(iOS 27.1, *) {
                    registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) {
                        (view: ProbeView, _: UITraitCollection) in
                        view.report()
                    }
                }
            #endif
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        private func report() {
            let value = bottomEdge
            guard value != reported else { return }
            reported = value
            onChange?(value)
        }

        /// The view spans the window, so its safe area is the window's.
        private var bottomEdge: BottomEdgeInset {
            #if targetEnvironment(macCatalyst)
                return BottomEdgeInset()
            #else
                guard let window else { return BottomEdgeInset() }
                #if !IGHOSTVT_LEGACY_IOS_SDK
                    if #available(iOS 27.1, *) {
                        let unused = BottomEdgeInset.unusedSafeArea(
                            bottomInset: safeAreaInsets.bottom,
                            windowSize: window.bounds.size,
                            hasVerticalBar: traitCollection.verticalBarEdge != .unspecified,
                        )
                        if unused > 0 { return BottomEdgeInset(unusedSafeArea: unused) }
                    }
                #endif
                return BottomEdgeInset(contentGap: BottomEdgeInset.contentGap(
                    statusBarCrossesTop: statusBarCrossesTop(of: window),
                ))
            #endif
        }

        /// Whether a status bar runs across the window's top, inside its
        /// safe area, rather than hidden or in a column down one side.
        private func statusBarCrossesTop(of window: UIWindow) -> Bool {
            guard let scene = window.windowScene,
                  let frame = scene.statusBarManager?.statusBarFrame,
                  !frame.isEmpty
            else { return false }
            let overlap = window.convert(frame, from: scene.coordinateSpace).intersection(window.bounds)
            return !overlap.isNull && overlap.minY <= 0 && overlap.maxY <= safeAreaInsets.top
                && overlap.width >= window.bounds.width / 2
        }
    }
}
