//
//  AdvancedSettingsView.swift
//  iGhostVT
//

import GhosttyTerminal
import SwiftUI
import UIKit

#if !targetEnvironment(macCatalyst)
    /// Less-common and troubleshooting settings for iPhone and iPad.
    struct AdvancedSettingsView: View {
        @AppStorage(DetailedTerminalLog.key) private var verboseTerminalLog = false
        @AppStorage(ZmodemSetting.key) private var zmodemEnabled = ZmodemSetting.defaultValue
        @AppStorage(SmoothScrolling.key) private var smoothScrolling = SmoothScrolling.defaultValue
        @AppStorage(SessionLaunch.key) private var opensNewSession = true
        @ObservedObject private var updates = UpdateCheck.shared
        @StateObject private var mcp = MCPServerModel()
        @State private var window: UIWindow?

        var body: some View {
            Form {
                if !AppEdition.isRemoteOnly {
                    ShellSettingsSection()
                    launchSection
                }
                fileTransferSection
                // MCP requires the local daemon, which Ghost Remote omits.
                if !AppEdition.isRemoteOnly {
                    MCPServerSection(model: mcp)
                }
                experimentalSection
                debugSection
                if UpdateCheck.isAvailable {
                    updatesSection
                }
            }
            .navigationTitle("Advanced")
            .navigationBarTitleDisplayMode(.inline)
            .mcpConsent(model: mcp, window: $window)
        }

        private var launchSection: some View {
            Section {
                Toggle("New Session at Launch", isOn: $opensNewSession)
            } footer: {
                Text("New Session at Launch starts a shell on this device when there is nothing to resume.")
                    .font(DS.Font.detail)
            }
        }

        private var fileTransferSection: some View {
            Section {
                Toggle("ZMODEM File Transfer", isOn: $zmodemEnabled)
            } header: {
                Text("File Transfer")
                    .font(DS.Font.caption)
            }
        }

        private var experimentalSection: some View {
            Section {
                Toggle("Smooth Scrolling", isOn: $smoothScrolling)
            } header: {
                Text("Experimental Features")
                    .font(DS.Font.caption)
            } footer: {
                Text(SmoothScrolling.note)
                    .font(DS.Font.detail)
            }
        }

        private var debugSection: some View {
            Section {
                Toggle("Detailed Terminal Log", isOn: $verboseTerminalLog)
                    .onChange(of: verboseTerminalLog, perform: DetailedTerminalLog.apply)
                NavigationLink {
                    LogViewerView()
                } label: {
                    Text("Logs")
                }
            } header: {
                Text("Debugging")
                    .font(DS.Font.caption)
            }
        }

        private var updatesSection: some View {
            Section {
                Button("Check for Updates") { updates.check(in: window) }
                    .disabled(updates.phase != .idle)
            } header: {
                Text("Updates")
                    .font(DS.Font.caption)
            }
        }
    }
#endif
