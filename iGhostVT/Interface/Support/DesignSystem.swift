//
//  DesignSystem.swift
//  iGhostVT
//

import SwiftUI
import UIKit

/// Shared design tokens for spacing, radii, typography, and motion.
enum DS {
    enum Padding {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    enum Radius {
        static let s: CGFloat = 6
        static let m: CGFloat = 12
        static let l: CGFloat = 16
    }

    /// Text roles resolved to a scaled point size at the view.
    /// Uses a multiplier rather than `dynamicTypeSize` because Catalyst ignores Dynamic Type scaling.
    enum Font {
        case title
        case heroTitle
        case control
        case controlEmphasis
        case body
        case label
        case labelEmphasis
        case detail
        case caption
        case captionEmphasis
        case symbol
        case heroSymbol
        case heroPrompt
        case code
        case codeCaption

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

        var weight: SwiftUI.Font.Weight {
            switch self {
            case .heroTitle: .bold
            case .title, .controlEmphasis, .labelEmphasis, .captionEmphasis: .semibold
            case .control: .medium
            case .heroSymbol: .light
            default: .regular
            }
        }

        var design: SwiftUI.Font.Design {
            switch self {
            case .heroPrompt, .code, .codeCaption: .monospaced
            default: .default
            }
        }

        func resolved(scale: CGFloat, category: UIContentSizeCategory) -> SwiftUI.Font {
            let base: CGFloat = switch self {
            case .heroSymbol: 52
            case .heroPrompt: 34
            default:
                UIFont.preferredFont(
                    forTextStyle: style,
                    compatibleWith: UITraitCollection(preferredContentSizeCategory: category),
                ).pointSize
            }
            return .system(size: base * scale, weight: weight, design: design)
        }
    }

    enum Motion {
        static let smooth = Animation.spring(response: 0.45, dampingFraction: 1.0)
        static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.9)
        static let structure = Animation.spring(response: 0.45, dampingFraction: 0.88)
    }
}

extension View {
    func font(_ role: DS.Font) -> some View {
        modifier(DSFontModifier(role: role))
    }
}

private struct DSFontModifier: ViewModifier {
    let role: DS.Font
    @Environment(\.interfaceTextScale) private var scale
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.font(role.resolved(scale: scale, category: UIContentSizeCategory(typeSize)))
    }
}
