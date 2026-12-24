//
//  DesignSystem+AppKit.swift
//  iGhostVT
//

import AppKit
import Combine

extension DS {
    /// At the step chosen in Settings. A view keeps up with changes by `textSizeDidChange`, as `StyledLabel` does.
    @MainActor
    static func font(_ role: TextRole) -> NSFont {
        let step = UserDefaults.standard.integer(forKey: InterfaceTextSize.key)
        return role.font(ofSize: role.size * InterfaceTextSize.scale(step: step))
    }

    /// Draws a symbol the way `font` draws text.
    @MainActor
    static func symbolConfiguration(_ role: TextRole) -> NSImage.SymbolConfiguration {
        NSImage.SymbolConfiguration(pointSize: font(role).pointSize, weight: role.weight)
    }

    /// Sent once `font` has the new size.
    @MainActor
    static var textSizeDidChange: PassthroughSubject<Void, Never> {
        _ = textSizeObservation
        return textSizeChanges
    }

    @MainActor
    private static let textSizeChanges = PassthroughSubject<Void, Never>()

    @MainActor
    private static let textSizeObservation = UserDefaults.observeChanges({
        UserDefaults.standard.integer(forKey: InterfaceTextSize.key)
    }) { _ in
        textSizeChanges.send()
    }

    /// The one way anything in the interface moves: frames, constants and `alphaValue` set in `changes`, and layout run
    /// there. With Reduce Motion on it goes straight to where it ends.
    @MainActor
    static func animate(_ spring: Spring, _ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                changes()
            }
            completion?()
            return
        }
        nonisolated(unsafe) let completion = completion
        NSAnimationContext.runAnimationGroup { context in
            // AppKit animates a view along a curve, never a spring: this one runs beside a critically damped spring,
            // which has 1% left to go after 7 / ω.
            context.duration = 7 / (spring.stiffness / spring.mass).squareRoot()
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.17, 0.2, 0.2, 1)
            context.allowsImplicitAnimation = true
            changes()
        } completionHandler: {
            MainActor.assumeIsolated { completion?() }
        }
    }
}

private extension DS.TextRole {
    /// The iPad's sizes at the 77% the Catalyst app was scaled to.
    var size: CGFloat {
        switch self {
        case .title, .control, .controlEmphasis, .body: 13
        case .label, .labelEmphasis: 11.5
        case .detail, .code: 10
        case .caption, .captionEmphasis: 9.25
        case .codeCaption: 8.5
        case .symbol: 15.5
        case .heroTitle, .heroPrompt: 26
        case .heroSymbol: 40
        }
    }
}
