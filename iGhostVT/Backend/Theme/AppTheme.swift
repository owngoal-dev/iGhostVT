//
//  AppTheme.swift
//  iGhostVT
//

import Combine
import Foundation
import GhosttyTerminal
import GhosttyTheme

/// Persists light/dark Ghostty theme selections and derives terminal/chrome colors.
@MainActor
final class AppTheme: ObservableObject {
    static let shared = AppTheme()

    struct Selection: Equatable {
        var lightName: String?
        var darkName: String?
    }

    @Published var selection: Selection {
        didSet {
            UserDefaults.standard.set(selection.lightName, forKey: Self.lightKey)
            UserDefaults.standard.set(selection.darkName, forKey: Self.darkKey)
            didChange.send()
        }
    }

    /// Sent once `selection` holds its new value (`$selection` publishes before).
    let didChange = PassthroughSubject<Void, Never>()

    private static let lightKey = "Theme.light"
    private static let darkKey = "Theme.dark"

    /// The catalog themes a fresh install runs — Apple's own terminal
    /// colours, so the app looks like the Mac's Terminal until someone picks
    /// otherwise. Named here, resolved from the catalog like any selection.
    static let defaultLightName = "Apple System Colors Light"
    static let defaultDarkName = "Apple System Colors"

    /// Those themes' backgrounds, for the moment the catalog has no answer.
    private static let defaultLightBackground = "FEFFFF"
    private static let defaultDarkBackground = "1E1E1E"
    private static let defaultLightForeground = "000000"
    private static let defaultDarkForeground = "FFFFFF"

    private init() {
        selection = Selection(
            lightName: UserDefaults.standard.string(forKey: Self.lightKey),
            darkName: UserDefaults.standard.string(forKey: Self.darkKey),
        )
    }

    var lightDefinition: GhosttyThemeDefinition? {
        GhosttyThemeCatalog.theme(named: selection.lightName ?? Self.defaultLightName)
    }

    var darkDefinition: GhosttyThemeDefinition? {
        GhosttyThemeCatalog.theme(named: selection.darkName ?? Self.defaultDarkName)
    }

    var terminalTheme: TerminalTheme {
        TerminalTheme(
            light: lightDefinition?.toTerminalConfiguration() ?? .alabaster,
            dark: darkDefinition?.toTerminalConfiguration() ?? .afterglow,
        )
    }
}

/// Dynamic colours, made anew on every read: they follow light and dark by themselves, not `selection`.
extension AppTheme {
    var backgroundColor: PlatformColor {
        .dynamic(
            light: PlatformColor(hex: lightDefinition?.background ?? Self.defaultLightBackground),
            dark: PlatformColor(hex: darkDefinition?.background ?? Self.defaultDarkBackground),
        )
    }

    /// The theme's text colour — what an empty pane writes in, so the
    /// placeholder reads on any background the theme paints, not only the
    /// one the system scheme would have chosen.
    var foregroundColor: PlatformColor {
        .dynamic(
            light: PlatformColor(hex: lightDefinition?.foreground ?? Self.defaultLightForeground),
            dark: PlatformColor(hex: darkDefinition?.foreground ?? Self.defaultDarkForeground),
        )
    }

    /// On the background, so it goes by the theme too.
    var hairlineColor: PlatformColor {
        let onDark = PlatformColor.white.withAlphaComponent(0.12)
        let onLight = PlatformColor.black.withAlphaComponent(0.12)
        return .dynamic(
            light: isDark(inDarkMode: false) ? onDark : onLight,
            dark: isDark(inDarkMode: true) ? onDark : onLight,
        )
    }

    /// Whether the theme for dark mode, or the one for light mode, is itself a dark one: any theme can be chosen for
    /// either. Its text tells, on a background of middling brightness too.
    func isDark(inDarkMode isDarkMode: Bool) -> Bool {
        Self.isDark(
            definition: isDarkMode ? darkDefinition : lightDefinition,
            inDarkMode: isDarkMode,
            customEntries: [],
        )
    }

    /// Whether the terminal surface currently presents a dark palette, accounting for both the chosen theme
    /// for the current appearance and any custom `background` / `foreground` overrides.
    func isDark(inDarkMode isDarkMode: Bool, customConfiguration: String) -> Bool {
        Self.isDark(
            definition: isDarkMode ? darkDefinition : lightDefinition,
            inDarkMode: isDarkMode,
            customEntries: GhosttyAppConfiguration.customEntries(in: customConfiguration),
        )
    }

    nonisolated static func isDark(
        definition: GhosttyThemeDefinition?,
        inDarkMode isDarkMode: Bool,
        customEntries: [(key: String, value: String)],
    ) -> Bool {
        var customBackground: InterfaceAccent.RGB?
        var customForeground: InterfaceAccent.RGB?
        for entry in customEntries {
            if entry.key == "background" {
                customBackground = entry.value.isEmpty ? nil : InterfaceAccent.RGB(hex: entry.value)
            } else if entry.key == "foreground" {
                customForeground = entry.value.isEmpty ? nil : InterfaceAccent.RGB(hex: entry.value)
            }
        }
        if let customBackground, customForeground == nil {
            return customBackground.luminance < 0.5
        }
        let background = customBackground ?? definition.flatMap { InterfaceAccent.RGB(hex: $0.background) }
        let foreground = customForeground ?? definition.flatMap { InterfaceAccent.RGB(hex: $0.foreground) }
        guard let background, let foreground else { return isDarkMode }
        return background.luminance < foreground.luminance
    }
}

extension PlatformColor {
    convenience init(hex: String) {
        self.init(rgb: InterfaceAccent.RGB(hex: hex) ?? InterfaceAccent.RGB(hexValue: 0))
    }

    /// Behind a chosen row or tab: the text colour at 12%.
    static var selectionFill: PlatformColor {
        .dynamic(light: .black.withAlphaComponent(0.12), dark: .white.withAlphaComponent(0.12))
    }

    /// The provider is `@Sendable` (nonisolated): colours are resolved on renderer threads, where a main-actor closure
    /// traps.
    static func dynamic(light: PlatformColor, dark: PlatformColor) -> PlatformColor {
        #if os(macOS)
            PlatformColor(name: nil) { @Sendable appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            }
        #else
            PlatformColor { @Sendable traits in
                traits.userInterfaceStyle == .dark ? dark : light
            }
        #endif
    }
}
