//
//  KeyboardSettingsSection.swift
//  iGhostVT
//

import SwiftUI

#if !targetEnvironment(macCatalyst)
    struct KeyboardSettingsSection: View {
        var body: some View {
            Section {
                NavigationLink {
                    KeyboardBarSettingsView()
                } label: {
                    Text("Accessory Keys")
                }
                NavigationLink {
                    ShortcutsSettingsView()
                } label: {
                    Text("Shortcuts")
                }
            } header: {
                Text("Keyboard")
                    .font(DS.Font.caption)
            }
        }
    }
#endif
