//
//  BottomEdgeInset.swift
//  iGhostVT
//

import SwiftUI
import UIKit

/// Bottom content spacing above the safe area, plus any unused bottom safe area
/// on landscape displays with a side vertical status bar (no Home indicator).
/// Applies only while no software keyboard or accessory bar is up.
struct BottomEdgeInset: Equatable {
    var unusedSafeArea: CGFloat = 0
    /// Nil on Mac or when `unusedSafeArea` is active.
    var contentGap: CGFloat?

    /// Bottom margin for the terminal column when `unusedSafeArea` is trimmed.
    static let terminalMargin: CGFloat = 6

    static func contentGap(statusBarCrossesTop: Bool) -> CGFloat {
        statusBarCrossesTop ? DS.Padding.l : DS.Padding.s
    }

    static func unusedSafeArea(bottomInset: CGFloat, windowSize: CGSize, hasVerticalBar: Bool) -> CGFloat {
        guard hasVerticalBar, windowSize.width > windowSize.height else { return 0 }
        return max(0, bottomInset)
    }
}

struct BottomEdgeInsetReader: View {
    @Binding var inset: BottomEdgeInset

    var body: some View {
        #if targetEnvironment(macCatalyst)
            EmptyView()
        #else
            WindowMetricReader(
                observesVerticalBarEdge: true,
                measure: Self.measure,
                onChange: { inset = $0 },
            )
        #endif
    }

    #if !targetEnvironment(macCatalyst)
        private static func measure(_ view: UIView) -> BottomEdgeInset {
            guard let window = view.window else { return BottomEdgeInset() }
            var unused: CGFloat = 0
            if #available(iOS 27.1, *) {
                unused = BottomEdgeInset.unusedSafeArea(
                    bottomInset: view.safeAreaInsets.bottom,
                    windowSize: window.bounds.size,
                    hasVerticalBar: view.traitCollection.verticalBarEdge != .unspecified,
                )
            }
            guard unused == 0 else { return BottomEdgeInset(unusedSafeArea: unused) }
            return BottomEdgeInset(contentGap: BottomEdgeInset.contentGap(
                statusBarCrossesTop: statusBarCrossesTop(of: window, topInset: view.safeAreaInsets.top),
            ))
        }

        private static func statusBarCrossesTop(of window: UIWindow, topInset: CGFloat) -> Bool {
            guard let scene = window.windowScene,
                  let frame = scene.statusBarManager?.statusBarFrame,
                  !frame.isEmpty
            else { return false }
            let overlap = window.convert(frame, from: scene.coordinateSpace).intersection(window.bounds)
            return !overlap.isNull && overlap.minY <= 0 && overlap.maxY <= topInset
                && overlap.width >= window.bounds.width / 2
        }
    #endif
}
