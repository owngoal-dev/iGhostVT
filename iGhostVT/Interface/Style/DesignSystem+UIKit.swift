//
//  DesignSystem+UIKit.swift
//  iGhostVT
//

import UIKit

extension DS {
    /// At the text size the system is set to now. A view keeps up with changes itself, as `StyledLabel` does.
    @MainActor
    static func font(_ role: TextRole) -> UIFont {
        let size: CGFloat = switch role {
        case .heroSymbol: 52
        case .heroPrompt: 34
        default: UIFont.preferredFont(forTextStyle: role.style).pointSize
        }
        return role.isMonospaced
            ? .monospacedSystemFont(ofSize: size, weight: role.weight)
            : .systemFont(ofSize: size, weight: role.weight)
    }

    /// The one way anything in the interface moves. With Reduce Motion on it goes straight to where it ends.
    @MainActor
    static func animate(_ spring: Spring, _ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            UIView.performWithoutAnimation(changes)
            completion?()
            return
        }
        let timing = UISpringTimingParameters(
            mass: spring.mass,
            stiffness: spring.stiffness,
            damping: spring.damping,
            initialVelocity: .zero,
        )
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
        animator.addAnimations(changes)
        if let completion {
            animator.addCompletion { _ in completion() }
        }
        animator.startAnimation()
    }
}

private extension DS.TextRole {
    var style: UIFont.TextStyle {
        switch self {
        case .title: .headline
        case .control, .controlEmphasis, .body: .body
        case .label, .labelEmphasis: .subheadline
        case .detail, .code: .footnote
        case .caption, .captionEmphasis: .caption1
        case .codeCaption: .caption2
        case .symbol: .title3
        case .heroSymbol, .heroPrompt, .heroTitle: .largeTitle
        }
    }

    var weight: UIFont.Weight {
        switch self {
        case .heroTitle: .bold
        case .title, .controlEmphasis, .labelEmphasis, .captionEmphasis: .semibold
        case .control: .medium
        case .heroSymbol: .light
        default: .regular
        }
    }

    var isMonospaced: Bool {
        switch self {
        case .heroPrompt, .code, .codeCaption: true
        default: false
        }
    }
}
