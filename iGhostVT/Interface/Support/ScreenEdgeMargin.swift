//
//  ScreenEdgeMargin.swift
//  iGhostVT
//

import SwiftUI
import UIKit

extension View {
    /// Bottom padding of at least `minimum` above the screen edge (`max(safeArea + padding, minimum)`).
    func bottomScreenMargin(_ padding: CGFloat, minimum: CGFloat) -> some View {
        modifier(BottomScreenMargin(padding: padding, minimum: minimum))
    }
}

private struct BottomScreenMargin: ViewModifier {
    let padding: CGFloat
    let minimum: CGFloat
    #if !targetEnvironment(macCatalyst)
        // Read from the UIWindow rather than a GeometryReader so padding changes cannot feed back into layout.
        @State private var safeArea: CGFloat = 0
    #endif

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
            content.padding(.bottom, max(padding, minimum))
        #else
            content
                .padding(.bottom, max(padding, minimum - safeArea))
                .background(WindowMetricReader(
                    measure: { $0.window?.safeAreaInsets.bottom },
                    onChange: { safeArea = $0 },
                ))
        #endif
    }
}
