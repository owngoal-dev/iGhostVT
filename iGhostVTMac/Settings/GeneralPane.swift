//
//  GeneralPane.swift
//  iGhostVT
//

import AppKit
import Combine

final class GeneralPane: NSViewController {
    private let shell = ShellPicker()
    private var changes: Set<AnyCancellable> = []

    override func loadView() {
        view = SettingsForm([
            SettingsRow("Default Shell", control: shell.menuButton, details: [
                shell.customField,
                SettingsNote("""
                Choose Automatic to use your login shell. Enter a custom \
                executable path when it is not listed above.
                """),
            ]),
            SettingsForm.separator(),
            sessionsRow(),
            helperRow(),
            SettingsForm.separator(),
            tabsRow(),
        ])
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        shell.load()
    }

    private func sessionsRow() -> NSView {
        let opensNewSession = SettingsButton.checkbox("New Session at Launch") { isOn in
            UserDefaults.standard.set(isOn, forKey: SessionLaunch.key)
        }
        opensNewSession.isOn = SessionLaunch.opensNewSession
        let keepAlive = SettingsButton.checkbox("Background Activities") { isOn in
            UserDefaults.standard.set(isOn, forKey: SessionKeepAlive.key)
        }
        let launchNote = SettingsNote("""
        New Session at Launch opens a shell on this Mac when \
        the app starts with nothing to resume.
        """)
        let keepAliveNote = SettingsNote(verbatim: "")
        // Remote access keeps sessions running, whatever was chosen; the choice comes back once it is off.
        let update: @MainActor (Bool) -> Void = { isHeld in
            keepAlive.isOn = SessionKeepAlive.isEnabled
            keepAlive.isEnabled = !isHeld
            keepAliveNote.stringValue = SessionKeepAlive.note(heldByRemoteAccess: isHeld)
        }
        update(SessionKeepAlive.isHeldByRemoteAccess)
        UserDefaults.observeChanges({ SessionKeepAlive.isHeldByRemoteAccess }, onChange: update).store(in: &changes)

        let row = SettingsRow(
            "Sessions",
            control: opensNewSession,
            details: [launchNote, keepAlive, keepAliveNote]
        )
        row.details.setCustomSpacing(DS.Padding.l, after: launchNote)
        return row
    }

    private func helperRow() -> NSView {
        let status = WrappingLabel(.body)
        status.preferredMaxLayoutWidth = SettingsForm.width - SettingsRow.paneLabelWidth - DS.Padding.m
        let row = SettingsRow("Terminal Helper", control: status, details: [
            SettingsNote("""
            iGhostVT opens terminals through a helper that runs in \
            the background, so sessions keep going while the app is \
            closed. It is set up automatically. To remove it, turn \
            iGhostVT off under Login Items in System Settings.
            """),
        ])
        MacLaunchAgent.shared.$status.sink { [weak row] in
            status.stringValue = $0.settingsDescription
            row?.isHidden = $0 == .unsupported
        }.store(in: &changes)
        return row
    }

    private func tabsRow() -> NSView {
        let recents = SettingsButton.checkbox("Recent Directories") { isOn in
            RecentDirectoryStore.shared.isEnabled = isOn
        }
        RecentDirectoryStore.shared.$isEnabled.sink { recents.isOn = $0 }.store(in: &changes)
        let grouping = SettingsButton.checkbox("Group Tabs by Device") { isOn in
            UserDefaults.standard.set(isOn, forKey: TabGrouping.key)
        }
        grouping.isOn = UserDefaults.standard.bool(forKey: TabGrouping.key)
        let recentsNote = SettingsNote("""
        Recent Directories lets New Tab offer the directories your \
        terminals have been in, on this Mac and on each paired \
        device. Turning it off forgets them.
        """)
        let row = SettingsRow("Tabs", control: recents, details: [
            recentsNote,
            grouping,
            SettingsNote("""
            Group Tabs by Device keeps each device's tabs together, \
            under its name in the sidebar, once a window has tabs \
            from more than one device. Click a device's name to fold \
            its tabs.
            """),
        ])
        row.details.setCustomSpacing(DS.Padding.l, after: recentsNote)
        return row
    }
}

private extension MacLaunchAgent.Status {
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

/// The default shell: Automatic, one the daemon lists, or a path typed in.
@MainActor
private final class ShellPicker {
    private(set) lazy var menuButton = SettingsPopUpButton(
        width: 262,
        label: String(localized: "Default Shell"),
        items: { [weak self] in self?.menuItems() ?? [] }
    )
    let customField = LiteralTextField(placeholder: String(localized: "Custom Path"), width: 231)

    /// Read by the daemon when spawning shells; empty means let the daemon pick.
    private static let key = "Shell.path"
    /// Nil until the daemon has answered: a stored path is not custom before that.
    private var available: [String]?
    private var isEditingCustom = false

    private var path: String {
        get { UserDefaults.standard.string(forKey: Self.key) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }

    private var isCustom: Bool {
        if isEditingCustom {
            return true
        }
        guard let available, !path.isEmpty else { return false }
        return !available.contains(path)
    }

    init() {
        customField.stringValue = path
        customField.onChange = { [weak self] in self?.path = $0 }
        // Left empty, the field goes and the button reads Automatic again.
        customField.onEndEditing = { [weak self] in
            guard let self, path.isEmpty else { return }
            isEditingCustom = false
            update()
        }
        update()
    }

    func load() {
        XPCDaemonTransport.listShells { paths in
            guard let paths else { return }
            Task { @MainActor [weak self] in
                self?.available = paths
                self?.update()
            }
        }
    }

    private func update() {
        menuButton.value = if isCustom {
            String(localized: "Custom")
        } else {
            path.isEmpty ? String(localized: "Automatic") : path
        }
        customField.isHidden = !isCustom
    }

    private func menuItems() -> [NSMenuItem] {
        let isCustom = isCustom
        return [item(String(localized: "Automatic"), path: ""), .separator()]
            + (available ?? []).map { item($0, path: $0) }
            + [
                .separator(),
                ActionMenuItem(String(localized: "Custom…"), isOn: isCustom) { [weak self] in self?.editCustom() },
            ]
    }

    private func item(_ title: String, path: String) -> NSMenuItem {
        ActionMenuItem(title, isOn: !isCustom && path == self.path) { [weak self] in
            guard let self else { return }
            isEditingCustom = false
            self.path = path
            customField.stringValue = path
            update()
        }
    }

    private func editCustom() {
        isEditingCustom = true
        customField.stringValue = path
        update()
        // The field is only now being laid out.
        DispatchQueue.main.async { [customField] in
            customField.window?.makeFirstResponder(customField)
        }
    }
}
