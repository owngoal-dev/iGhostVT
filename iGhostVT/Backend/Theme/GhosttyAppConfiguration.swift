import Foundation
import GhosttyTerminal

/// Runtime Ghostty overlay config.
/// Writes `font-size` here too so config reloads preserve the preference over the library's base default;
/// on Mac, pins CJK ranges via `font-codepoint-map` only (bare `font-family = PingFang SC` stretches cells).
enum GhosttyAppConfiguration {
    @MainActor
    static func removeTemporaryFiles() {
        do {
            try FileManager.default.removeItem(at: TerminalController.managedConfigDirectory)
        } catch CocoaError.fileNoSuchFile {
            // Clean launch has no directory yet.
        } catch {
            AppLog.warning(.ghostty, "Could not remove temporary configurations: \(error)")
        }
    }

    @MainActor
    static func terminal(custom: String = customConfiguration) -> TerminalConfiguration {
        TerminalConfiguration { builder in
            #if os(iOS) && !targetEnvironment(macCatalyst) && !GHOST_REMOTE
                // Ghostty adds up `font-family` lines, so one of the user's would only be the fallback for this one.
                if let family = TerminalFonts.shared.family,
                   !customEntries(in: custom).contains(where: { $0.key == "font-family" })
                {
                    builder.withFontFamily(family)
                }
            #endif
            builder.withFontSize(TerminalFontSize.drawn(TerminalFontSize.size(offset: 0)))
            builder.withCursorStyleBlink(true)
            builder.withCustom("window-padding-color", "extend")
            #if os(macOS) || targetEnvironment(macCatalyst)
                for range in ["U+4E00-U+9FFF", "U+3400-U+4DBF", "U+F900-U+FAFF", "U+3000-U+303F", "U+FF00-U+FFEF"] {
                    builder.withCustom("font-codepoint-map", "\(range)=PingFang SC")
                }
                if WindowTranslucency.isEnabled {
                    builder.withCustom("background-opacity", "0")
                    builder.withCustom("alpha-blending", "native")
                } else {
                    // Already the engine's default, except in a native Mac build, where it would change how heavy text looks.
                    builder.withCustom("alpha-blending", "linear-corrected")
                }
                // Left unset, a native Mac build sends ⌥ as Alt on a US layout instead of typing the character it makes.
                builder.withCustom("macos-option-as-alt", "false")
            #endif
        }
    }

    // MARK: - The user's own lines

    static let customConfigurationKey = "Terminal.customConfiguration"

    static var customConfiguration: String {
        UserDefaults.standard.string(forKey: customConfigurationKey) ?? ""
    }

    /// Reverses smart quotes/dashes that ghostty does not parse as config syntax.
    static func straighteningPunctuation(_ text: String) -> String {
        let replacements: [(String, String)] = [
            ("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{201E}", "\""),
            ("\u{2018}", "'"), ("\u{2019}", "'"),
            ("\u{2014}", "--"), ("\u{2013}", "-"),
        ]
        return replacements.reduce(text) { text, pair in
            text.replacingOccurrences(of: pair.0, with: pair.1)
        }
    }

    /// The user set the padding above and below the rows, so the app leaves it alone.
    static func overridesRowPadding(in custom: String) -> Bool {
        overrides("window-padding-y", in: custom)
    }

    static func overridesColumnPadding(in custom: String) -> Bool {
        overrides("window-padding-x", in: custom)
    }

    private static func overrides(_ padding: String, in custom: String) -> Bool {
        customEntries(in: custom).contains { $0.key == padding || $0.key == "window-padding-balance" }
    }

    static func customEntries(in text: String) -> [(key: String, value: String)] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"),
                  let separator = line.firstIndex(of: "=")
            else { return nil }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !key.contains(where: \.isWhitespace) else { return nil }
            return (key, value)
        }
    }

    /// Appends user lines onto both theme appearances so custom `background`/`palette` wins over the theme.
    @MainActor
    static func theme(custom: String = customConfiguration) -> TerminalTheme {
        let theme = AppTheme.shared.terminalTheme
        let entries = customEntries(in: custom)
        guard !entries.isEmpty else { return theme }
        func withEntries(_ base: TerminalConfiguration) -> TerminalConfiguration {
            TerminalConfiguration(startingFrom: base) { builder in
                for entry in entries {
                    builder.withCustom(entry.key, entry.value)
                }
            }
        }
        return TerminalTheme(light: withEntries(theme.light), dark: withEntries(theme.dark))
    }

    @MainActor
    static func renderedConfig(for colorScheme: TerminalColorScheme) -> String {
        let theme = theme()
        let themeConfiguration = colorScheme == .dark ? theme.dark : theme.light
        return [
            TerminalConfiguration.default.rendered,
            terminal().rendered,
            themeConfiguration.rendered,
        ]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n") + "\n"
    }
}
