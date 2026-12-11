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
                SettingsValueRow(title: "Version", value: Self.versionDescription)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Version")
                    .accessibilityValue(Self.versionDescription)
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
#else
    @MainActor
    enum AboutSettingsSection {}
#endif

extension AboutSettingsSection {
    /// "1.1.0 (87)", shared with the Mac's About pane.
    static var versionDescription: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
