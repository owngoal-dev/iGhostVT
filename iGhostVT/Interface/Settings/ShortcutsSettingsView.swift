//
//  ShortcutsSettingsView.swift
//  iGhostVT
//

import SwiftUI

#if !targetEnvironment(macCatalyst)
    /// Per-shortcut enable switches for iPhone and iPad, plus the system Control-Space input-source toggle.
    struct ShortcutsSettingsView: View {
        /// Flipped on every change so the rows re-read UserDefaults.
        @State private var revision = 0
        @AppStorage(InputSourceSwitch.key) private var switchesInputSource = InputSourceSwitch.defaultValue

        var body: some View {
            Form {
                ForEach(ShortcutGroup.allCases, id: \.self) { group in
                    Section {
                        ForEach(KeyShortcuts.listed(in: group), id: \.id) { shortcut in
                            row(shortcut)
                        }
                    } header: {
                        Text(group.title)
                            .font(DS.Font.caption)
                    }
                }
                Section {
                    shortcutToggle(
                        String(localized: "Switch Keyboard Language"),
                        key: "⌃" + NSLocalizedString("Space", comment: "Key name: the space bar"),
                        isOn: $switchesInputSource,
                    )
                } header: {
                    Text("System")
                        .font(DS.Font.caption)
                } footer: {
                    Text("With more than one keyboard language added, Control-Space switches between them.")
                        .font(DS.Font.detail)
                }
                Section {} footer: {
                    Text("A shortcut that is off hands its key to the program running in the terminal. Escape always reaches the terminal.")
                        .font(DS.Font.detail)
                }
            }
            .navigationTitle("Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
        }

        private func row(_ shortcut: KeyShortcut) -> some View {
            shortcutToggle(
                shortcut.title,
                key: shortcut.display,
                isOn: Binding(
                    get: { _ = revision; return shortcut.isEnabled },
                    set: { enabled in
                        KeyShortcuts.setEnabled(enabled, for: shortcut)
                        revision += 1
                    },
                ),
            )
        }

        private func shortcutToggle(_ title: String, key: String, isOn: Binding<Bool>) -> some View {
            Toggle(isOn: isOn) {
                HStack {
                    Text(title)
                    Spacer()
                    Text(key)
                        .foregroundColor(.secondary)
                        .padding(.trailing, DS.Padding.s)
                }
            }
        }
    }
#endif
