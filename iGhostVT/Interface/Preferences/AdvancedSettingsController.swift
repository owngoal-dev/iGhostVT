//
//  AdvancedSettingsController.swift
//  iGhostVT
//

import UIKit

/// Default shell, launch, file transfer, MCP, scrolling, logs and updates. Ghost Remote has no shell, helper or
/// MCP server of its own, and leaves those out.
final class AdvancedSettingsController: SettingsPageController {
    private let shell = SettingsMenuCell("Shell", label: "Default Shell")
    private let shellPath = SettingsFieldCell(label: "Custom Path")
    private let newSession = SettingsSwitchCell("New Session at Launch") { isOn in
        UserDefaults.standard.set(isOn, forKey: SessionLaunch.key)
    }

    private let zmodem = SettingsSwitchCell("ZMODEM File Transfer") { isOn in
        UserDefaults.standard.set(isOn, forKey: ZmodemSetting.key)
    }

    private lazy var mcpServer = SettingsSwitchCell("MCP Server") { [weak self] isOn in
        self?.mcp.setEnabled(isOn)
    }

    private let authorizedApps = SettingsCell("Authorized Apps")
    private lazy var forgetApps = SettingsButtonCell("Forget All", isDestructive: true) { [weak self] in
        self?.mcp.forgetClients()
    }

    private let smoothScrolling = SettingsSwitchCell("Smooth Scrolling") { isOn in
        UserDefaults.standard.set(isOn, forKey: SmoothScrolling.key)
    }

    private let detailedLog = SettingsSwitchCell("Detailed Terminal Log") { isOn in
        UserDefaults.standard.set(isOn, forKey: DetailedTerminalLog.key)
        DetailedTerminalLog.apply(isOn)
    }

    private lazy var logs = link("Logs") { LogViewerController() }
    private lazy var checkForUpdates = SettingsButtonCell("Check for Updates") { [weak self] in
        self?.updates.check(in: self?.view.window)
    }

    private let mcp = MCPServerModel()
    private let updates = UpdateCheck.shared
    private var addresses: [String: AddressCell] = [:]

    /// Read by the daemon when it starts a shell; empty lets it pick.
    private nonisolated static let shellPathKey = "Shell.path"
    /// Nil until the daemon has answered. Before that a path is not called custom, or the field would flash in.
    private var availableShells: [String]?
    private var isEditingShellPath = false

    init() {
        super.init(title: String(localized: "Advanced"))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let field = shellPath.field
        field.placeholder = String(localized: "Custom Path")
        field.text = chosenShell
        field.keyboardType = .asciiCapable
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.smartInsertDeleteType = .no
        if #available(iOS 17.0, *) {
            field.inlinePredictionType = .no
        }
        field.addAction(UIAction { [weak field] _ in
            UserDefaults.standard.set(field?.text ?? "", forKey: Self.shellPathKey)
        }, for: .editingChanged)
        // While it is edited an empty path is on its way to another, and the field stays.
        shellPath.onBegin = { [weak self] in self?.isEditingShellPath = true }
        shellPath.onCommit = { [weak self] in
            // Left empty, the field goes away and the menu says Automatic again.
            guard let self, chosenShell.isEmpty else { return }
            isEditingShellPath = false
            refresh()
        }

        follow(updates)
        follow(mcp)
        follow {
            [
                UserDefaults.standard.string(forKey: Self.shellPathKey) ?? "",
                String(SessionLaunch.opensNewSession),
                String(ZmodemSetting.isEnabled),
                String(SmoothScrolling.isEnabled),
                String(UserDefaults.standard.bool(forKey: DetailedTerminalLog.key)),
            ]
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !AppEdition.isRemoteOnly else { return }
        XPCDaemonTransport.listShells { [weak self] paths in
            guard let paths else { return }
            Task { @MainActor in
                self?.availableShells = paths
                self?.refresh()
            }
        }
    }

    // An app may only ask for access while this page is up; leaving it, for the logs too, turns down whoever waits.

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        mcp.setWindow(view.window)
        mcp.pageAppeared()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        mcp.pageDisappeared()
    }

    override func makeSections() -> [Section] {
        var sections: [Section] = []
        if !AppEdition.isRemoteOnly {
            sections.append(shellSection())
            newSession.isOn = SessionLaunch.opensNewSession
            sections.append(Section(
                id: "launch",
                footer: String(
                    localized: "New Session at Launch starts a shell on this device when there is nothing to resume."
                ),
                cells: [newSession]
            ))
        }
        zmodem.isOn = ZmodemSetting.isEnabled
        sections.append(Section(id: "transfer", header: String(localized: "File Transfer"), cells: [zmodem]))
        if !AppEdition.isRemoteOnly {
            sections.append(mcpSection())
        }
        smoothScrolling.isOn = SmoothScrolling.isEnabled
        sections.append(Section(
            id: "experimental",
            header: String(localized: "Experimental Features"),
            footer: SmoothScrolling.note,
            cells: [smoothScrolling]
        ))
        detailedLog.isOn = UserDefaults.standard.bool(forKey: DetailedTerminalLog.key)
        sections.append(Section(id: "debugging", header: String(localized: "Debugging"), cells: [detailedLog, logs]))
        if UpdateCheck.isAvailable {
            checkForUpdates.isEnabled = updates.phase == .idle
            sections.append(Section(id: "updates", header: String(localized: "Updates"), cells: [checkForUpdates]))
        }
        return sections
    }

    // MARK: - Default shell

    private var chosenShell: String {
        UserDefaults.standard.string(forKey: Self.shellPathKey) ?? ""
    }

    private var isCustomShell: Bool {
        if isEditingShellPath {
            return true
        }
        guard let availableShells, !chosenShell.isEmpty else { return false }
        return !availableShells.contains(chosenShell)
    }

    private func shellSection() -> Section {
        let isCustom = isCustomShell
        let title = if isCustom {
            String(localized: "Custom")
        } else if chosenShell.isEmpty {
            String(localized: "Automatic")
        } else {
            chosenShell
        }
        shell.show(title, menu: shellMenu(isCustom: isCustom))
        return Section(
            id: "shell",
            header: String(localized: "Default Shell"),
            footer: String(localized: """
            Choose Automatic to use the default login shell. Custom paths \
            must not include the bootstrap root, which can change when the \
            environment is recreated.
            """),
            cells: isCustom ? [shell, shellPath] : [shell]
        )
    }

    private func shellMenu(isCustom: Bool) -> UIMenu {
        func choice(_ title: String, path: String) -> UIAction {
            UIAction(title: title, state: !isCustom && chosenShell == path ? .on : .off) { [weak self] _ in
                self?.chooseShell(path)
            }
        }
        let custom = UIAction(title: String(localized: "Custom…"), state: isCustom ? .on : .off) { [weak self] _ in
            self?.editShellPath()
        }
        return UIMenu(children: [
            choice(String(localized: "Automatic"), path: ""),
            UIMenu(options: .displayInline, children: (availableShells ?? []).map { choice($0, path: $0) }),
            UIMenu(options: .displayInline, children: [custom]),
        ])
    }

    private func chooseShell(_ path: String) {
        shellPath.field.text = path
        UserDefaults.standard.set(path, forKey: Self.shellPathKey)
        isEditingShellPath = false
        shellPath.field.resignFirstResponder()
        refresh()
    }

    private func editShellPath() {
        isEditingShellPath = true
        refresh()
        // The row comes in with this turn's layout.
        DispatchQueue.main.async { [weak self] in
            self?.shellPath.field.becomeFirstResponder()
        }
    }

    // MARK: - MCP

    private func mcpSection() -> Section {
        let status = mcp.status
        mcpServer.isOn = status.isEnabled
        mcpServer.isEnabled = !status.isUnavailable
        var cells: [UITableViewCell] = [mcpServer]
        if status.isEnabled {
            authorizedApps.value = status.authorizedClients.formatted()
            cells += mcp.addresses.map(addressCell)
            cells.append(authorizedApps)
            if status.authorizedClients > 0 {
                cells.append(forgetApps)
            }
        }
        return Section(id: "mcp", header: String(localized: "MCP"), footer: MCPServerModel.note, cells: cells)
    }

    private func addressCell(_ address: String) -> AddressCell {
        if let cell = addresses[address] {
            return cell
        }
        let cell = AddressCell(address: address) { [weak self] in self?.mcp.copy(address) }
        addresses[address] = cell
        return cell
    }
}

/// An address that copies itself when tapped and can still be selected by hand.
private final class AddressCell: UITableViewCell {
    private let copyAddress: () -> Void
    private let text = UITextView()

    init(address: String, copy: @escaping () -> Void) {
        copyAddress = copy
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none
        isAccessibilityElement = true
        accessibilityLabel = address
        accessibilityHint = String(localized: "Copy Address")
        accessibilityTraits = .button

        text.text = address
        text.font = DS.font(.code)
        text.textColor = .secondaryLabel
        text.backgroundColor = .clear
        text.isEditable = false
        text.isScrollEnabled = false
        text.textContainer.lineFragmentPadding = 0
        text.textContainer.maximumNumberOfLines = 1
        text.textContainer.lineBreakMode = .byTruncatingMiddle
        text.textContainerInset = UIEdgeInsets(
            top: SettingsCell.verticalMargin + 2,
            left: 0,
            bottom: SettingsCell.verticalMargin + 2,
            right: 0
        )
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        text.addGestureRecognizer(tap)
        text.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(text)
        let margins = contentView.layoutMarginsGuide
        let bottom = text.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottom.priority = .required - 1
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: contentView.topAnchor),
            text.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            text.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            bottom,
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            text.font = DS.font(.code)
        }
    }

    /// The text view has taps of its own, for the selection.
    override func gestureRecognizer(
        _ gesture: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
    ) -> Bool {
        gesture.view is UITextView
    }

    @objc private func tapped() {
        copyAddress()
    }

    override func accessibilityActivate() -> Bool {
        copyAddress()
        return true
    }
}
