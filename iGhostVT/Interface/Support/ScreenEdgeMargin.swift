//
//  ScreenEdgeMargin.swift
//  iGhostVT
//

import SwiftUI
import UIKit

extension View {
    /// Bottom padding of at least `minimum` above the screen edge (`max(safeArea + padding, minimum)`),
    /// or `aboveHomeIndicator` above the iPhone Home indicator when nothing sits underneath.
    func bottomScreenMargin(_ padding: CGFloat, minimum: CGFloat, aboveHomeIndicator: CGFloat? = nil) -> some View {
        modifier(BottomScreenMargin(padding: padding, minimum: minimum, aboveHomeIndicator: aboveHomeIndicator))
    }
}

private struct BottomScreenMargin: ViewModifier {
    let padding: CGFloat
    let minimum: CGFloat
    let aboveHomeIndicator: CGFloat?
    #if !targetEnvironment(macCatalyst)
        // Read from the UIWindow rather than a GeometryReader so padding changes cannot feed back into layout.
        @State private var safeArea: CGFloat = 0
    #endif

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
            content.padding(.bottom, max(padding, minimum))
        #else
            content
                .padding(.bottom, bottom)
                .background(WindowMetricReader(
                    measure: { $0.window?.safeAreaInsets.bottom },
                    onChange: { safeArea = $0 },
                ))
        #endif
    }

    #if !targetEnvironment(macCatalyst)
        /// Measured height of the iPhone Home indicator zone above the screen's bottom edge.
        private static let homeIndicatorZone: CGFloat = 13

        private var bottom: CGFloat {
            // Negative offset into the bottom safe area to sit just above the Home indicator on Face ID iPhones.
            if let aboveHomeIndicator, safeArea > 0, UIDevice.current.userInterfaceIdiom == .phone {
                return Self.homeIndicatorZone + aboveHomeIndicator - safeArea
            }
            return max(padding, minimum - safeArea)
        }
    #endif
}
