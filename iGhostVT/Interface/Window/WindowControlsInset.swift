//
//  WindowControlsInset.swift
//  iGhostVT
//

import SwiftUI
import UIKit

/// Inset taken by windowed iPadOS 26+ corner controls (excluded from plain safe area),
/// plus the leading safe area (read via UIKit because SwiftUI's GeometryReader reported zero).
struct WindowControlsInset: Equatable {
    var top: CGFloat = 0
    var leading: CGFloat = 0
    var safeAreaLeading: CGFloat = 0
}

struct WindowControlsInsetReader: View {
    @Binding var inset: WindowControlsInset

    var body: some View {
        WindowMetricReader(measure: Self.measure, onChange: { inset = $0 })
    }

    private static func measure(_ view: UIView) -> WindowControlsInset {
        let safeAreaLeading = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
            ? view.safeAreaInsets.right
            : view.safeAreaInsets.left
        #if targetEnvironment(macCatalyst)
            return WindowControlsInset(safeAreaLeading: safeAreaLeading)
        #else
            guard #available(iOS 26.0, *), view.window != nil else {
                return WindowControlsInset(safeAreaLeading: safeAreaLeading)
            }
            let vertical = view.directionalEdgeInsets(for: .safeArea(cornerAdaptation: .vertical))
            let horizontal = view.directionalEdgeInsets(for: .safeArea(cornerAdaptation: .horizontal))
            // Subtract directional leading from leading (not left) so RTL edge insets aren't misread as controls.
            return WindowControlsInset(
                top: max(0, vertical.top - view.safeAreaInsets.top),
                leading: max(0, horizontal.leading - safeAreaLeading),
                safeAreaLeading: safeAreaLeading,
            )
        #endif
    }
}

extension EnvironmentValues {
    @Entry var windowControlsLeading: CGFloat = 0
}
