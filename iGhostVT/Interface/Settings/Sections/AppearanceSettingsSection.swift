//
//  AppearanceSettingsSection.swift
//  iGhostVT
//

import SwiftUI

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
