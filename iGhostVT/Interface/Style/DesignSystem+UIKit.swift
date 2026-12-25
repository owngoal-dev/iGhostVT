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
        return role.font(ofSize: size)
    }

    /// A symbol set beside text of this role. `UIButton` draws one that names no scale at `.large`, a quarter too big.
    @MainActor
    static func symbolConfiguration(_ role: TextRole) -> UIImage.SymbolConfiguration {
        UIImage.SymbolConfiguration(font: font(role), scale: .medium)
    }

    /// The one way anything in the interface moves. With Reduce Motion on it goes straight to where it ends.
    @MainActor
    static func animate(
        _ spring: Spring,
        after delay: TimeInterval = 0,
        _ changes: @escaping () -> Void,
        completion: (() -> Void)? = nil
    ) {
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
        animator.startAnimation(afterDelay: delay)
    }
}

extension UIColor {
    /// `share` of the opacity it has: `withAlphaComponent` would replace it, and `.secondaryLabel` is translucent itself.
    func faded(to share: CGFloat) -> UIColor {
        UIColor { traits in
            let color = self.resolvedColor(with: traits)
            return color.withAlphaComponent(color.cgColor.alpha * share)
        }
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
}
