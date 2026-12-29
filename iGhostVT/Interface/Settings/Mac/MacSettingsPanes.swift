//
//  MacSettingsPanes.swift
//  iGhostVT
//

import SwiftUI

#if targetEnvironment(macCatalyst)

    /// Panes of the Mac settings window, one per toolbar item, backed by the same stores as iOS Settings.
    enum MacSettingsPane: String, CaseIterable {
        case general
        case appearance
        case keyboard
        case remote
        case configuration
        case advanced
        case about

        var title: String {
            switch self {
            case .general: String(localized: "General")
            case .appearance: String(localized: "Appearance")
            case .keyboard: String(localized: "Keyboard")
            case .remote: String(localized: "Remote")
            case .configuration: String(localized: "Configuration")
            case .advanced: String(localized: "Advanced")
            case .about: String(localized: "About")
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintpalette"
            case .keyboard: "keyboard"
            case .remote: "network"
            case .configuration: "doc.text"
            case .advanced: "gearshape.2"
            case .about: "info.circle"
            }
        }

        /// The height of a pane whose content scrolls — a list, a file, a
        /// log — in the app's points. Nil for a pane the window fits to.
        var fixedHeight: CGFloat? {
            switch self {
            case .general, .appearance, .advanced, .remote: nil
            case .keyboard, .configuration, .about: 560
            }
        }

        @MainActor @ViewBuilder
        var content: some View {
            switch self {
            case .general: MacGeneralPane()
            case .appearance: MacAppearancePane()
            case .keyboard: MacShortcutsPane()
            case .remote: MacRemotePane()
            case .configuration: MacConfigurationPane()
            case .advanced: MacAdvancedPane()
            case .about: MacAboutPane()
            }
        }
    }

    private struct MacGeneralPane: View {
        @AppStorage(SessionLaunch.key) private var opensNewSession = true
        @AppStorage(SessionKeepAlive.key) private var keepAlive = true
        @AppStorage(SessionKeepAlive.remoteAccessKey) private var heldByRemoteAccess = false
        @ObservedObject private var agent = MacLaunchAgent.shared
        @ObservedObject private var recents = RecentDirectoryStore.shared
        @AppStorage(TabGrouping.key) private var groupsByDevice = false

        var body: some View {
            MacSettingsForm {
                shellRow
                Divider()
                MacSettingsRow("Sessions") {
                    MacCheckbox(String(localized: "New Session at Launch"), isOn: $opensNewSession)
                } details: {
                    MacSettingsNote(
                        """
                        New Session at Launch opens a shell on this Mac when \
                        the app starts with nothing to resume.
                        """,
                    )
                    MacCheckbox(
                        String(localized: "Background Activities"),
                        isOn: SessionKeepAlive.toggleBinding(
                            keepAlive: $keepAlive,
                            heldByRemoteAccess: heldByRemoteAccess
                        ),
                    )
                    .disabled(heldByRemoteAccess)
                    .padding(.top, DS.Padding.s)
                    MacSettingsNote(SessionKeepAlive.note(heldByRemoteAccess: heldByRemoteAccess))
                }
                if agent.status != .unsupported {
                    MacSettingsRow("Terminal Helper", alignment: .firstTextBaseline) {
                        Text(agent.status.settingsDescription)
                    } details: {
                        MacSettingsNote(
                            """
                            iGhostVT opens terminals through a helper that runs in \
                            the background, so sessions keep going while the app is \
                            closed. It is set up automatically. To remove it, turn \
                            iGhostVT off under Login Items in System Settings.
                            """,
                        )
                    }
                    .accessibilityElement(children: .combine)
                }
                Divider()
                tabsRow
            }
        }

        private var shellRow: some View {
            ShellPicker { title in
                MacPopupLabel(title: title)
            } content: { menu, customField in
                MacSettingsRow("Default Shell") {
                    menu
                } details: {
                    if let customField {
                        customField
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 300)
                    }
                    MacSettingsNote(
                        """
                        Choose Automatic to use your login shell. Enter a custom \
                        executable path when it is not listed above.
                        """,
                    )
                }
            }
        }

        private var tabsRow: some View {
            MacSettingsRow("Tabs") {
                MacCheckbox(String(localized: "Recent Directories"), isOn: $recents.isEnabled)
            } details: {
                MacSettingsNote(
                    """
                    Recent Directories lets New Tab offer the directories your \
                    terminals have been in, on this Mac and on each paired \
                    device. Turning it off forgets them.
                    """,
                )
                MacCheckbox(String(localized: "Group Tabs by Device"), isOn: $groupsByDevice)
                    .padding(.top, DS.Padding.s)
                MacSettingsNote(
                    """
                    Group Tabs by Device keeps each device's tabs together, \
                    under its name in the sidebar, once a window has tabs \
                    from more than one device. Click a device's name to fold \
                    its tabs.
                    """,
                )
            }
        }
    }

    private struct MacAppearancePane: View {
        @AppStorage(AppearancePreference.key) private var appearance = AppearancePreference.system.rawValue
        @AppStorage(TerminalFontSize.key) private var terminalFontSize = TerminalFontSize.default
        @AppStorage(InterfaceTextSize.key) private var interfaceTextStep = 0

        var body: some View {
            let appearanceTitle = AppearancePreference.title(for: appearance)
            MacSettingsForm {
                MacSettingsRow("Appearance") {
                    Menu {
                        AppearancePreferenceItems(rawValue: $appearance)
                    } label: {
                        MacPopupLabel(title: appearanceTitle)
                    }
                    .frame(maxWidth: 200)
                    .accessibilityLabel("Appearance")
                    .accessibilityValue(appearanceTitle)
                }
                MacSettingsRow("Light Theme") {
                    MacThemeMenuButton(slot: .light)
                }
                MacSettingsRow("Dark Theme") {
                    MacThemeMenuButton(slot: .dark)
                } details: {
                    MacSettingsNote(
                        "Themes come from the Ghostty theme catalog and apply to every tab in every window.",
                    )
                }
                Divider()
                MacFontRow()
                MacSettingsRow("Terminal") {
                    sizeControl(
                        "Terminal",
                        text: TerminalFontSize.formatted(terminalFontSize),
                        value: $terminalFontSize,
                        in: TerminalFontSize.range,
                    )
                }
                MacSettingsRow("Interface") {
                    sizeControl(
                        "Interface",
                        text: Self.percent(interfaceTextStep),
                        value: $interfaceTextStep,
                        in: InterfaceTextSize.steps,
                    )
                } details: {
                    MacSettingsNote(
                        """
                        Every tab follows the terminal size. A tab you make bigger or \
                        smaller keeps the difference until you choose Actual Size. The \
                        interface size scales every label and control.
                        """,
                    )
                }
            }
        }

        // Value beside a label-hidden stepper: a Stepper's own label sits on its own line here.
        private func sizeControl(
            _ title: LocalizedStringKey,
            text: String,
            value: Binding<Int>,
            in range: ClosedRange<Int>,
        ) -> some View {
            HStack(spacing: DS.Padding.m) {
                SizeValue(text: text)
                Stepper(title, value: value, in: range)
                    .labelsHidden()
            }
        }

        static func percent(_ step: Int) -> String {
            "\(Int((InterfaceTextSize.scale(step: step) * 100).rounded()))%"
        }

        /// Extremes of both rows so the hidden ZStack reserves a shared width and aligns both steppers.
        static var widestValues: [String] {
            [
                TerminalFontSize.formatted(TerminalFontSize.range.upperBound),
                TerminalFontSize.formatted(TerminalFontSize.range.lowerBound),
                percent(InterfaceTextSize.steps.upperBound),
                percent(InterfaceTextSize.steps.lowerBound),
            ]
        }

        private struct SizeValue: View {
            let text: String

            var body: some View {
                ZStack(alignment: .trailing) {
                    ForEach(Array(MacAppearancePane.widestValues.enumerated()), id: \.offset) { _, candidate in
                        Text(verbatim: candidate).hidden()
                    }
                    Text(verbatim: text)
                }
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
            }
        }
    }

    /// The row is there while there is a font to choose.
    private struct MacFontRow: View {
        @ObservedObject private var fonts = TerminalFonts.shared
        @State private var window: UIWindow?

        var body: some View {
            if !fonts.fonts.isEmpty {
                let title = fonts.family ?? String(localized: "Default")
                MacSettingsRow("Font") {
                    HStack(spacing: DS.Padding.m) {
                        Menu {
                            // `set: fonts.choose` crashes the compiler of Xcode 26.6 in a Release build.
                            Picker("Font", selection: Binding(get: { fonts.family }, set: { fonts.choose($0) })) {
                                Text("Default").tag(String?.none)
                                ForEach(fonts.fonts, id: \.folder) { font in
                                    Text(verbatim: font.family).tag(String?.some(font.family))
                                }
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        } label: {
                            MacPopupLabel(title: title)
                        }
                        .accessibilityLabel("Font")
                        .accessibilityValue(title)
                        if let font = fonts.chosen, fonts.isRemovable(font) {
                            MacInlineIconButton(symbol: "trash", label: "Remove") {
                                FontRemoval.confirm(font, in: window)
                            }
                        }
                    }
                    .background(WindowReader(window: $window))
                }
            }
        }
    }

    private struct MacAdvancedPane: View {
        @AppStorage(DetailedTerminalLog.key) private var verboseTerminalLog = false
        @AppStorage(ZmodemSetting.key) private var zmodemEnabled = ZmodemSetting.defaultValue
        @AppStorage(SmoothScrolling.key) private var smoothScrolling = SmoothScrolling.defaultValue
        @StateObject private var mcp = MCPServerModel()
        @State private var window: UIWindow?
        @State private var isShowingMCP = false

        var body: some View {
            MacSettingsForm {
                MacSettingsRow("File Transfer") {
                    MacCheckbox(String(localized: "ZMODEM File Transfer"), isOn: $zmodemEnabled)
                }
                Divider()
                mcpRow
                Divider()
                MacSettingsRow("Experimental Features") {
                    MacCheckbox(String(localized: "Smooth Scrolling"), isOn: $smoothScrolling)
                } details: {
                    MacSettingsNote(SmoothScrolling.note)
                }
                Divider()
                MacSettingsRow("Debugging") {
                    MacCheckbox(String(localized: "Detailed Terminal Log"), isOn: $verboseTerminalLog)
                        .onChange(of: verboseTerminalLog, perform: DetailedTerminalLog.apply)
                }
                Divider()
                MacSettingsRow("Logs") {
                    logFile(AppLog.currentFile ?? AppLog.journalDirectory, label: "Open App Log")
                } details: {
                    logFile(URL(fileURLWithPath: iGhostVTProtocol.daemonLogPath), label: "Open Helper Log")
                }
            }
        }

        private var mcpRow: some View {
            MacSettingsRow("MCP") {
                HStack(alignment: .firstTextBaseline, spacing: DS.Padding.s) {
                    MacCheckbox(
                        String(localized: "MCP Server"),
                        isOn: Binding(get: { mcp.status.isEnabled }, set: { mcp.setEnabled($0) }),
                    )
                    .disabled(mcp.status.isUnavailable)
                    if mcp.status.isEnabled {
                        MacInlineIconButton(symbol: "arrow.up.right.circle.fill", label: "MCP Server") {
                            isShowingMCP = true
                        }
                    }
                }
                .mcpConsent(model: mcp, window: $window)
            } details: {
                MacSettingsNote(MCPServerModel.note)
            }
            .sheet(isPresented: $isShowingMCP) {
                MacMCPServerSheet(model: mcp)
            }
            // Close the sheet if MCP is disabled externally (e.g. CLI or another window).
            .onChange(of: mcp.status.isEnabled) { enabled in
                if !enabled {
                    isShowingMCP = false
                }
            }
        }

        private func logFile(_ url: URL, label: LocalizedStringKey) -> some View {
            HStack(spacing: DS.Padding.xs) {
                Text(verbatim: url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                MacInlineIconButton(symbol: "arrow.up.right.circle.fill", label: label) {
                    open(url)
                }
            }
        }

        /// Opens the log file in Console, or its containing folder in Finder if not written yet.
        private func open(_ url: URL) {
            let target = FileManager.default.fileExists(atPath: url.path)
                ? url
                : url.deletingLastPathComponent()
            UIApplication.shared.open(target)
        }
    }

    /// The app's name and version over every license it ships under.
    private struct MacAboutPane: View {
        var body: some View {
            VStack(spacing: 0) {
                VStack(spacing: DS.Padding.xs) {
                    // Shaped the way the Dock draws an app icon.
                    Image("AlertIcon")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1),
                        )
                        .accessibilityHidden(true)
                    Text(verbatim: "iGhostVT")
                        .font(DS.Font.title)
                    HStack(spacing: DS.Padding.xs) {
                        Text("Version")
                        Text(verbatim: AppVersion.description)
                    }
                    .font(DS.Font.detail)
                    .foregroundColor(.secondary)
                    .accessibilityElement(children: .combine)
                }
                .padding(DS.Padding.l)
                .frame(maxWidth: .infinity)
                MacLicensesBrowser()
                    .padding([.horizontal, .bottom], DS.Padding.xl)
            }
        }
    }

    extension MacLaunchAgent.Status {
        var settingsDescription: String {
            switch self {
            case .enabled: String(localized: "On")
            case .needsApproval: String(localized: "Waiting for Approval")
            case .rebinding: String(localized: "Updating")
            case .needsRelocation: String(localized: "Not in Applications")
            case .notRegistered: String(localized: "Off")
            case .brokenInstallation: String(localized: "Broken Installation")
            case let .failed(reason): reason
            case .notApplicable, .unsupported: String(localized: "Not Available")
            }
        }
    }

#endif
