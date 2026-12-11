//
//  AppearanceSettingsSection.swift
//  iGhostVT
//

import SwiftUI

#if !targetEnvironment(macCatalyst)
    /// Appearance, theme slots, and terminal text size (iOS uses Dynamic Type for interface chrome).
    struct AppearanceSettingsSection: View {
        @ObservedObject private var theme = AppTheme.shared
        @AppStorage(AppearancePreference.key) private var appearance = AppearancePreference.system.rawValue
        @AppStorage(TerminalFontSize.key) private var terminalFontSize = TerminalFontSize.default

        var body: some View {
            let appearanceTitle = AppearancePreference.title(for: appearance)
            let fontSizeDescription = TerminalFontSize.formatted(terminalFontSize)
            Section {
                HStack {
                    Text("Appearance")
                        .layoutPriority(1)
                    Spacer()
                    Menu {
                        AppearancePreferenceItems(rawValue: $appearance)
                    } label: {
                        HStack(spacing: DS.Padding.xs) {
                            Text(verbatim: appearanceTitle)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .imageScale(.small)
                        }
                    }
                    .accessibilityLabel("Appearance")
                    .accessibilityValue(appearanceTitle)
                }
                themeRow(for: .light)
                themeRow(for: .dark)
                Stepper(value: $terminalFontSize, in: TerminalFontSize.range) {
                    SettingsValueRow(title: "Text Size", value: fontSizeDescription, lineLimit: 1)
                }
                .accessibilityLabel("Text Size")
                .accessibilityValue(fontSizeDescription)
            } header: {
                // Not "Appearance": that is the first row's name.
                Text("Display")
                    .font(DS.Font.caption)
            } footer: {
                Text("Every tab follows Text Size. A tab you make bigger or smaller keeps the difference until you choose Actual Size.")
                    .font(DS.Font.detail)
            }
        }

        private func themeRow(for slot: ThemeSlot) -> some View {
            let label = slot.label(in: theme.selection)
            return NavigationLink {
                ThemeListView(slot: slot)
            } label: {
                HStack {
                    Text(slot.title)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: DS.Padding.m)
                    Text(verbatim: label)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .accessibilityLabel(slot.title)
            .accessibilityValue(label)
        }
    }
#endif

/// Appearance menu items shared with Mac; uses Buttons because Catalyst renders a Picker inside a Menu as a submenu.
struct AppearancePreferenceItems: View {
    @Binding var rawValue: String

    var body: some View {
        ForEach(AppearancePreference.allCases) { choice in
            Button {
                rawValue = choice.rawValue
            } label: {
                if rawValue == choice.rawValue {
                    Label(choice.title, systemImage: "checkmark")
                } else {
                    Text(verbatim: choice.title)
                }
            }
        }
    }
}

extension AppearancePreference {
    static func title(for rawValue: String) -> String {
        (Self(rawValue: rawValue) ?? .system).title
    }
}

extension TerminalFontSize {
    static func formatted(_ size: Int) -> String {
        String.localizedStringWithFormat(
            NSLocalizedString("%lld pt", comment: "A font size in points"),
            size,
        )
    }
}
