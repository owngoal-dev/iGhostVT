//
//  TextSize.swift
//  iGhostVT
//

import CoreGraphics
import Foundation

/// Step multiplier for interface text roles (used on Mac Catalyst where Dynamic Type does not scale text styles).
enum InterfaceTextSize {
    static let key = "Interface.textSizeStep"
    static let steps = -4 ... 8

    static func scale(step: Int) -> CGFloat {
        pow(1.1, CGFloat(min(max(step, steps.lowerBound), steps.upperBound)))
    }
}

/// Base terminal font size (Settings ▸ Text Size); per-tab zoom is stored separately as an offset.
enum TerminalFontSize {
    static let key = "Terminal.fontSize"

    #if os(macOS) || targetEnvironment(macCatalyst)
        static let `default` = 12
    #else
        static let `default` = 10
    #endif

    /// Matches libghostty's zoom limits.
    static let range = 4 ... 64

    static var base: Int {
        let value = UserDefaults.standard.object(forKey: key) as? Int ?? `default`
        return clamped(value)
    }

    static var preferred: Float {
        Float(base)
    }

    static func size(offset: Int) -> Float {
        Float(clamped(base + offset))
    }

    private static func clamped(_ value: Int) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    static func formatted(_ size: Int) -> String {
        String.localizedStringWithFormat(
            NSLocalizedString("%lld pt", comment: "A font size in points"),
            size,
        )
    }
}
