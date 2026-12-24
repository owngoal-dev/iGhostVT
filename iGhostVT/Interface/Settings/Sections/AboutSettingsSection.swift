//
//  AboutSettingsSection.swift
//  iGhostVT
//

import SwiftUI

#if !targetEnvironment(macCatalyst)
    /// App version, licenses, Ghostty configuration, and advanced settings.
    struct AboutSettingsSection: View {
        var body: some View {
            Section {
                SettingsValueRow(title: "Version", value: AppVersion.description)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Version")
                    .accessibilityValue(AppVersion.description)
                NavigationLink {
                    LicensesView()
                } label: {
                    Text("Licenses")
                }
                NavigationLink {
                    GhosttyConfigurationView()
                } label: {
                    Text("Ghostty Configuration")
                }
                NavigationLink {
                    AdvancedSettingsView()
                } label: {
                    Text("Advanced")
                }
            } header: {
                Text("About")
                    .font(DS.Font.caption)
            }
        }
    }
#endif
