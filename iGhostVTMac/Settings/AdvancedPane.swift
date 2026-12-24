//
//  AdvancedPane.swift
//  iGhostVT
//

import AppKit
import Combine

final class AdvancedPane: NSViewController {
    private let mcp = MCPServerModel()
    private weak var mcpSheet: MCPServerSheet?
    private var changes: Set<AnyCancellable> = []

    override func loadView() {
        view = SettingsForm([
            SettingsRow("File Transfer", control: checkbox(
                "ZMODEM File Transfer",
                key: ZmodemSetting.key,
                isOn: ZmodemSetting.isEnabled,
            )),
            SettingsForm.separator(),
            mcpRow(),
            SettingsForm.separator(),
            SettingsRow("Experimental Features", control: checkbox(
                "Smooth Scrolling",
                key: SmoothScrolling.key,
                isOn: SmoothScrolling.isEnabled,
            ), details: [SettingsNote(verbatim: SmoothScrolling.note)]),
            SettingsForm.separator(),
            SettingsRow("Debugging", control: checkbox(
                "Detailed Terminal Log",
                key: DetailedTerminalLog.key,
                isOn: UserDefaults.standard.bool(forKey: DetailedTerminalLog.key),
                onChange: DetailedTerminalLog.apply,
            )),
            SettingsForm.separator(),
            logsRow(),
        ])
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        mcp.setWindow(view.window)
        mcp.pageAppeared()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        mcp.pageDisappeared()
    }

    private func checkbox(
        _ title: String.LocalizationValue,
        key: String,
        isOn: Bool,
        onChange: @escaping (Bool) -> Void = { _ in },
    ) -> NSView {
        let checkbox = SettingsButton.checkbox(title) { isOn in
            UserDefaults.standard.set(isOn, forKey: key)
            onChange(isOn)
        }
        checkbox.isOn = isOn
        return checkbox
    }

    private func mcpRow() -> NSView {
        let checkbox = SettingsButton.checkbox("MCP Server") { [mcp] in mcp.setEnabled($0) }
        let details = SettingsButton.arrow("MCP Server") { [weak self] in self?.showMCPDetails() }
        mcp.$status.sink { [weak self] status in
            checkbox.isOn = status.isEnabled
            checkbox.isEnabled = !status.isUnavailable
            details.isHidden = !status.isEnabled
            // Turned off elsewhere, from the command line say.
            if !status.isEnabled, let sheet = self?.mcpSheet {
                sheet.dismiss(nil)
            }
        }.store(in: &changes)
        return SettingsRow(
            "MCP",
            control: SettingsRow.inline(checkbox, details),
            baseline: checkbox,
            details: [SettingsNote(verbatim: MCPServerModel.note)],
        )
    }

    private func showMCPDetails() {
        let sheet = MCPServerSheet(mcp)
        mcpSheet = sheet
        presentAsSheet(sheet)
    }

    private func logsRow() -> NSView {
        let app = logFile(AppLog.currentFile ?? AppLog.journalDirectory, label: "Open App Log")
        let helper = logFile(URL(fileURLWithPath: iGhostVTProtocol.daemonLogPath), label: "Open Helper Log")
        return SettingsRow("Logs", control: app.row, baseline: app.name, details: [helper.row])
    }

    private func logFile(_ url: URL, label: String.LocalizationValue) -> (row: NSView, name: NSView) {
        let name = StyledLabel(.body)
        name.stringValue = url.lastPathComponent
        name.lineBreakMode = .byTruncatingMiddle
        let row = SettingsRow.inline(name, SettingsButton.arrow(label) {
            // In Console; its folder in Finder while there is no file yet.
            let exists = FileManager.default.fileExists(atPath: url.path)
            openInSystem(exists ? url : url.deletingLastPathComponent())
        })
        row.spacing = DS.Padding.xs
        return (row, name)
    }
}
