//
//  GlassView.swift
//  iGhostVT
//

import UIKit

/// Liquid Glass from iOS 26, a material below. What it carries goes in `contentView`.
final class GlassView: UIVisualEffectView {
    enum Shape: Equatable {
        case capsule
        case rounded(CGFloat)
    }

    enum Look {
        case bar
        /// Thicker below iOS 26, for text that is read rather than glanced at.
        case card
    }

    private let shape: Shape
    private let look: Look
    private let isInteractive: Bool

    init(shape: Shape, look: Look = .bar, isInteractive: Bool = false) {
        self.shape = shape
        self.look = look
        self.isInteractive = isInteractive
        super.init(effect: nil)
        if #available(iOS 26.0, *) {
            cornerConfiguration = switch shape {
            case .capsule: .capsule()
            case let .rounded(radius): .corners(radius: .fixed(radius))
            }
        } else {
            clipsToBounds = true
            layer.cornerCurve = .continuous
        }
        setShown(true)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Inside an animation the glass forms or dissolves in place. What is on it fades by its own `alpha`.
    func setShown(_ isShown: Bool) {
        if #available(iOS 26.0, *) {
            guard isShown else {
                effect = nil
                return
            }
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = isInteractive
            effect = glass
        } else {
            effect = isShown ? UIBlurEffect(style: look == .card ? .systemMaterial : .systemUltraThinMaterial) : nil
            if look == .card {
                backgroundColor = isShown ? .systemBackground.withAlphaComponent(0.5) : .clear
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if #available(iOS 26.0, *) { return }
        layer.cornerRadius = switch shape {
        case .capsule: min(bounds.width, bounds.height) / 2
        case let .rounded(radius): radius
        }
    }
}

/// Lets the glass in its `contentView` sample one region and blend; a plain container below iOS 26.
/// Its glass is drawn over everything else in it, so a badge belongs outside.
final class GlassGroupView: UIVisualEffectView {
    init(spacing: CGFloat) {
        super.init(effect: nil)
        if #available(iOS 26.0, *) {
            let container = UIGlassContainerEffect()
            container.spacing = spacing
            effect = container
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
