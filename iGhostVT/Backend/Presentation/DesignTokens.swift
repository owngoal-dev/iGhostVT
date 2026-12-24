//
//  DesignTokens.swift
//  iGhostVT
//

import Foundation

/// Shared design tokens for spacing, radii, typography, and motion.
enum DS {
    // The Mac's are the same table at the 77% the Catalyst app was scaled to.
    #if os(macOS)
        enum Padding {
            static let xs: CGFloat = 3
            static let s: CGFloat = 6
            static let m: CGFloat = 9
            static let l: CGFloat = 12
            static let xl: CGFloat = 18
        }

        enum Radius {
            static let s: CGFloat = 5
            static let m: CGFloat = 9
            static let l: CGFloat = 12
        }
    #else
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
    #endif

    enum Spring {
        case smooth
        case snappy
        case structure
        /// The software keyboard's own curve.
        case keyboard
    }

    enum TextRole {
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
    }
}

extension DS.Spring {
    var mass: CGFloat {
        self == .keyboard ? 3 : 1
    }

    var stiffness: CGFloat {
        guard let feel else { return 1000 }
        let frequency = 2 * CGFloat.pi / feel.response
        return frequency * frequency
    }

    var damping: CGFloat {
        guard let feel else { return 500 }
        return 4 * CGFloat.pi * feel.dampingFraction / feel.response
    }

    private var feel: (response: CGFloat, dampingFraction: CGFloat)? {
        switch self {
        case .smooth: (0.45, 1)
        case .snappy: (0.28, 0.9)
        case .structure: (0.45, 0.88)
        case .keyboard: nil
        }
    }
}
