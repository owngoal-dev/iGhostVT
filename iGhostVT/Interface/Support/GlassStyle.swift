import SwiftUI
import UIKit

extension View {
    /// Liquid Glass on iOS 26+, material fallback below.
    /// `geometryGroup()` (iOS 17+) keeps glass/material moving in one transaction with its content during layout shifts.
    func barGlass(in shape: some Shape, interactive: Bool = true, floatsOverContent: Bool = false) -> some View {
        barGlassBackground(in: shape, interactive: interactive, floatsOverContent: floatsOverContent)
            .barGeometryGroup()
    }

    /// Materializes glass independently instead of morphing into neighboring controls when swapping bar sets.
    @ViewBuilder
    func glassMaterializes() -> some View {
        if #available(iOS 26.0, *) {
            glassEffectTransition(.materialize)
        } else {
            self
        }
    }

    /// Liquid Glass card on iOS 26+, clipped material card below.
    @ViewBuilder
    func cardGlass(in shape: some Shape) -> some View {
        if #available(iOS 26.0, *) {
            clipShape(shape)
                .glassEffect(.regular, in: shape)
        } else {
            clipShape(shape)
                .background(.regularMaterial)
                .background(Color(UIColor.systemBackground).opacity(0.5))
                .clipShape(shape)
        }
    }

    @ViewBuilder
    private func barGlassBackground(in shape: some Shape, interactive: Bool, floatsOverContent: Bool) -> some View {
        if #available(iOS 26.0, *) {
            if WindowTranslucency.isEnabled, !floatsOverContent {
                background(Color.primary.opacity(0.08), in: shape)
            } else {
                glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
            }
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }

    @ViewBuilder
    private func barGeometryGroup() -> some View {
        if #available(iOS 17.0, *) {
            geometryGroup()
        } else {
            self
        }
    }
}

/// Shares one Liquid Glass sampling region across sibling bar controls on iOS 26+.
struct GlassBarContainer<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}
