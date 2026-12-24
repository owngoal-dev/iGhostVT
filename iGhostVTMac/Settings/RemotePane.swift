//
//  RemotePane.swift
//  iGhostVT
//

import AppKit
import Combine

/// This Mac as a device others open terminals on, and the devices it opens them on.
final class RemotePane: NSViewController {
    private let model = RemoteAccessModel()
    private let directory = RemoteHostDirectory.shared
    private var update: () -> Void = {}
    /// What is in the field; empty means the name set on the device.
    private var name = RemoteDeviceIdentity.chosenName ?? ""
    private var relayAlert: AlertViewController?
    private var changes: AnyCancellable?
    private var relayRequests: AnyCancellable?

    override func loadView() {
        let rows = [accessRow(), relayRow(), nameRow()]
        let lists = [
            listRow(
                "Authorized",
                button: "Authorized Devices",
                note: "Devices that may open terminals on this one.",
                count: { [model] in model.status.devices.count },
                sheet: { [model] in AuthorizedDevicesSheet(model) },
            ),
            listRow(
                "Accessible",
                button: "Accessible Devices",
                note: "Devices this one can open terminals on.",
                count: { [directory] in directory.paired.count },
                sheet: { AccessibleDevicesSheet() },
            ),
        ]
        view = SettingsForm(rows.map(\.row) + [SettingsForm.separator()] + lists.map(\.row))
        update = {
            for row in rows + lists {
                row.update()
            }
        }
        update()
        // Both are sent ahead of the change.
        changes = model.objectWillChange.merge(with: directory.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.update() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        model.appear()
        directory.start()
        relayRequests = RelayImport.pending.receive(on: DispatchQueue.main)
            .map { _ in () }
            .merge(with: NotificationCenter.default.publisher(for: AlertViewController.didDisappear)
                .receive(on: DispatchQueue.main)
                .map { _ in () })
            .sink { [weak self] in self?.askAboutRelay() }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        relayRequests = nil
        saveName()
        model.disappear()
    }

    /// Once nothing else is being asked in the window. Every answer, and none, clears the request.
    private func askAboutRelay() {
        guard relayAlert == nil, let request = RelayImport.pending.value,
              let window = view.window, !AlertViewController.isShowing(in: window)
        else { return }
        let alert = RelayImport.alert(for: request) { [weak self] in
            self?.relayAlert = nil
            RelayImport.pending.send(nil)
        }
        relayAlert = alert
        alert.present(in: window)
    }

    private func saveName() {
        guard name != (RemoteDeviceIdentity.chosenName ?? "") else { return }
        model.setName(name)
    }

    // MARK: - Rows

    private typealias Row = (row: NSView, update: () -> Void)

    private func accessRow() -> Row {
        let allow = SettingsButton.checkbox("Allow Remote Access") { [model] in model.setEnabled($0) }
        let problem = StyledLabel(.detail, color: .systemRed)
        problem.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return (SettingsRow("Remote Access", control: allow, details: [problem]), { [model] in
            allow.isOn = model.isEnabled
            allow.isEnabled = model.hasLoaded && !model.status.isUnavailable
            let text = RemoteDeviceText.problem(model)
            problem.stringValue = text ?? ""
            problem.isHidden = text == nil
        })
    }

    /// Only once a .vtrpsc file has been opened: no relay, no row.
    private func relayRow() -> Row {
        let name = StyledLabel(.body)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let remove = SettingsButton.icon("xmark.circle.fill", "Remove") { RelayConfigurationStore.remove() }
        let status = WrappingLabel(.detail, color: .secondaryLabelColor, lines: 2)
        let row = SettingsRow(
            "Relay",
            control: SettingsRow.inline(name, remove),
            baseline: name,
            details: [status],
        )
        return (row, { [model, directory] in
            row.isHidden = directory.relay == nil
            guard let relay = directory.relay else { return }
            name.stringValue = relay.name
            let state = RelayStatusText.describe(model.status, directory: directory)
            status.stringValue = [relay.endpointDescription, state?.text].compactMap(\.self).joined(separator: " · ")
            status.textColor = state?.isProblem == true ? .systemRed : .secondaryLabelColor
        })
    }

    private func nameRow() -> Row {
        let field = LiteralTextField(placeholder: RemoteDeviceIdentity.systemName, width: 231)
        field.stringValue = name
        field.onChange = { [weak self] in self?.name = $0 }
        field.onSubmit = { [weak self] in self?.saveName() }
        return (SettingsRow("Name", control: field, details: [
            SettingsNote(
                "Your other devices see this device by this name. Leave it empty to use the name set on the device.",
            ),
        ]), {})
    }

    private func listRow(
        _ title: String.LocalizationValue,
        button: String.LocalizationValue,
        note: String.LocalizationValue,
        count: @escaping () -> Int,
        sheet: @escaping () -> NSViewController,
    ) -> Row {
        let label = StyledLabel(.body)
        let open = SettingsButton.arrow(button) { [weak self] in self?.presentAsSheet(sheet()) }
        let row = SettingsRow(
            title,
            control: SettingsRow.inline(label, open),
            baseline: label,
            details: [SettingsNote(note)],
        )
        return (row, {
            label.stringValue = String.localizedStringWithFormat(
                NSLocalizedString("%lld Devices", comment: "Count of devices in a list"),
                count(),
            )
        })
    }
}
