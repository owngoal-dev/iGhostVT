//
//  InterfaceAccent.swift
//  iGhostVT
//

import Foundation
import GhosttyTheme

/// Derives the UI accent color from the active terminal theme's blue slot (12 dark / 4 light, darkened for contrast).
enum InterfaceAccent {
    /// Plain sRGB values readable from AppKit drawing threads.
    struct RGB: Equatable {
        var red: Double
        var green: Double
        var blue: Double

        static let white = RGB(red: 1, green: 1, blue: 1)

        init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        init(hexValue value: UInt32) {
            self.init(
                red: Double((value >> 16) & 0xFF) / 255,
                green: Double((value >> 8) & 0xFF) / 255,
                blue: Double(value & 0xFF) / 255,
            )
        }

        /// Parses `#rrggbb` or `rrggbb`; returns nil for anything else.
        init?(hex: String) {
            var hex = hex.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if hex.hasPrefix("#") { hex.removeFirst() }
            guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
            self.init(hexValue: value)
        }

        init(_ color: PlatformColor) {
            #if os(macOS)
                let color = color.usingColorSpace(.sRGB) ?? color
            #endif
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            self.init(red: red, green: green, blue: blue)
        }

        /// WCAG relative luminance.
        var luminance: Double {
            func linear(_ channel: Double) -> Double {
                let channel = min(max(channel, 0), 1)
                return channel <= 0.039_28 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        func contrast(with other: RGB) -> Double {
            let (a, b) = (luminance, other.luminance)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }

        /// Every channel scaled alike: HSB brightness, hue and saturation kept.
        func darkened(by factor: Double) -> RGB {
            RGB(red: red * factor, green: green * factor, blue: blue * factor)
        }

        var color: PlatformColor {
            PlatformColor(rgb: self)
        }
    }

    /// The accent for each appearance, always resolved — a theme without
    /// one has the asset catalog's in its place.
    struct Pair: Equatable {
        var light: RGB
        var dark: RGB
    }

    private static let minimumContrast = 3.0

    /// The accent of one theme with the user's lines read over it; nil
    /// when nothing in it qualifies. A line whose colour is not hex (an
    /// X11 name, which ghostty also takes) is passed over and the theme's
    /// own colour stands.
    static func derive(from definition: GhosttyThemeDefinition?, custom: [(key: String, value: String)]) -> RGB? {
        guard let definition else { return nil }
        var palette = definition.palette
        var backgroundHex = definition.background
        for entry in custom {
            switch entry.key {
            case "background" where RGB(hex: entry.value) != nil:
                backgroundHex = entry.value
            case "palette":
                // `N=#rrggbb`; a later line wins, as in ghostty.
                let parts = entry.value.split(separator: "=", maxSplits: 1)
                if parts.count == 2, RGB(hex: String(parts[1])) != nil,
                   let index = Int(parts[0].trimmingCharacters(in: .whitespaces))
                {
                    palette[index] = String(parts[1])
                }
            default:
                break
            }
        }
        guard let background = RGB(hex: backgroundHex) else { return nil }
        let isDark = background.luminance < 0.5
        for slot in isDark ? [12, 4] : [4, 12] {
            guard var color = palette[slot].flatMap(RGB.init(hex:)) else { continue }
            let mustReadOn = isDark ? [RGB.white] : [RGB.white, background]
            var steps = 0
            while mustReadOn.contains(where: { color.contrast(with: $0) < minimumContrast }), steps < 60 {
                color = color.darkened(by: 0.95)
                steps += 1
            }
            if isDark, color.contrast(with: background) < minimumContrast { continue }
            return color
        }
        return nil
    }

    /// The accent for what Settings holds now.
    @MainActor
    static var current: Pair {
        let theme = AppTheme.shared
        let custom = GhosttyAppConfiguration.customConfiguration
        if let cached, cached.selection == theme.selection, cached.custom == custom {
            return cached.pair
        }
        let entries = GhosttyAppConfiguration.customEntries(in: custom)
        let pair = Pair(
            light: derive(from: theme.lightDefinition, custom: entries) ?? catalogAccent(isDark: false),
            dark: derive(from: theme.darkDefinition, custom: entries) ?? catalogAccent(isDark: true),
        )
        cached = (theme.selection, custom, pair)
        return pair
    }

    @MainActor
    private static func catalogAccent(isDark: Bool) -> RGB {
        let accent = PlatformColor(named: "AccentColor") ?? .systemBlue
        #if os(macOS)
            var resolved = RGB(accent)
            NSAppearance(named: isDark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                resolved = RGB(accent)
            }
            return resolved
        #else
            return RGB(accent.resolvedColor(with: UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)))
        #endif
    }

    @MainActor
    private static var cached: (selection: AppTheme.Selection, custom: String, pair: Pair)?

    @MainActor
    static var color: PlatformColor {
        .dynamic(light: current.light.color, dark: current.dark.color)
    }

    /// Windows already open. A new one calls this for itself.
    @MainActor
    static func applyToWindows() {
        #if os(macOS)
            MacAccentColor.update(current)
        #else
            #if targetEnvironment(macCatalyst)
                CatalystAccentColor.update(current)
            #endif
            let tint = color
            for window in UIApplication.shared.connectedWindows {
                window.tintColor = tint
            }
        #endif
    }
}

extension PlatformColor {
    convenience init(rgb: InterfaceAccent.RGB) {
        #if os(macOS)
            self.init(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        #else
            self.init(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        #endif
    }
}
