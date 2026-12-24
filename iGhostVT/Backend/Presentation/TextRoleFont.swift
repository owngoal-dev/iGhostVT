//
//  TextRoleFont.swift
//  iGhostVT
//

#if os(macOS)
    import AppKit

    typealias PlatformFont = NSFont
#else
    import UIKit

    typealias PlatformFont = UIFont
#endif

/// Everything of a role's font but its size, which each platform has its own table for.
extension DS.TextRole {
    var weight: PlatformFont.Weight {
        switch self {
        case .heroTitle: .bold
        case .title, .controlEmphasis, .labelEmphasis, .captionEmphasis: .semibold
        case .control: .medium
        case .heroSymbol: .light
        default: .regular
        }
    }

    func font(ofSize size: CGFloat) -> PlatformFont {
        switch self {
        case .heroPrompt, .code, .codeCaption: .monospacedSystemFont(ofSize: size, weight: weight)
        default: .systemFont(ofSize: size, weight: weight)
        }
    }
}
