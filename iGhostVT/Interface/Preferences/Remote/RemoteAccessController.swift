//
//  RemoteAccessController.swift
//  iGhostVT
//

import UIKit

/// This device as a host, the relay, and the devices it can open terminals on.
final class RemoteAccessController: SettingsPageController {
    private let model = RemoteAccessModel()
    private let directory = RemoteHostDirectory.shared
    private let sessions = RemoteSessionCatalog.shared

    private let name = SettingsFieldCell("Name", label: "Name")
    private lazy var allow = SettingsSwitchCell("Allow Remote Access") { [weak self] isOn in
        self?.model.setEnabled(isOn)
    }

    private let status = SettingsCell("Status")
    private lazy var pairNew = SettingsButtonCell("Pair New Device…") { [weak self] in self?.showPairingCode() }

    private let relayName = SettingsCell("Relay")
    private let relayAddress = SettingsCell("Address")
    private let relayStatus = SettingsCell("Status")
    private lazy var removeRelay = SettingsButtonCell("Remove Relay", isDestructive: true) { [weak self] in
        self?.confirmRelayRemoval()
    }

    private let emptyNote: SettingsCell = {
        let cell = SettingsCell(verbatim: "")
        cell.titleLabel.textColor = .secondaryLabel
        return cell
    }()

    /// One row per device and list, kept so that a device that stays keeps its row.
    private var devices: [String: SettingsCell] = [:]
    private var isBeginningPairing = false

    init() {
        super.init(title: String(localized: "Remote Access"))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        name.field.placeholder = RemoteDeviceIdentity.systemName
        name.field.text = RemoteDeviceIdentity.chosenName
        name.onBegin = { [weak field = name.field] in
            if field?.text?.isEmpty != false {
                field?.text = RemoteDeviceIdentity.systemName
            }
        }
        name.onCommit = { [weak self] in self?.saveName() }
        let refresher = UIRefreshControl()
        refresher.addAction(UIAction { [weak self] _ in self?.lookAgain() }, for: .valueChanged)
        refreshControl = refresher
        follow(model)
        follow(directory)
        follow(sessions)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.appear()
        RemoteHostDirectory.shared.start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        saveName()
        model.disappear()
    }

    /// The lists stay as they are until the new answers are in.
    private func lookAgain() {
        Task { [weak self, model, directory] in
            async let status: Void = model.refresh()
            await directory.refresh()
            await status
            self?.refreshControl?.endRefreshing()
        }
    }

    override func makeSections() -> [Section] {
        var sections = [thisDevice()]
        // Devices stay on the list with remote access off, to be removed from it. Ghost Remote lets none in.
        if !AppEdition.isRemoteOnly, model.isEnabled || !model.status.devices.isEmpty {
            sections.append(authorizedDevices())
        }
        if let relay = directory.relay {
            sections.append(relaySection(relay))
        }
        let found = directory.unpairedNearby + directory.unpairedAtRelay
        if !directory.paired.isEmpty {
            sections.append(Section(
                id: "accessible",
                header: String(localized: "Accessible Devices"),
                cells: directory.paired.map(row(for:))
            ))
        } else if found.isEmpty {
            emptyNote.titleLabel.text = RemoteDeviceText.emptyDirectoryMessage(hasRelay: directory.relay != nil)
            sections.append(Section(id: "empty", cells: [emptyNote]))
        }
        if !found.isEmpty {
            sections.append(Section(
                id: "other",
                header: String(localized: "Other Devices"),
                cells: found.map(row(for:))
            ))
        }
        return sections
    }

    // MARK: - This device

    private func thisDevice() -> Section {
        guard !AppEdition.isRemoteOnly else { return Section(id: "device", cells: [name]) }
        allow.isOn = model.isEnabled
        allow.isEnabled = model.hasLoaded && !model.status.isUnavailable
        var cells: [UITableViewCell] = [name, allow]
        if let problem = RemoteDeviceText.problem(model) {
            show(problem, isProblem: true, in: status)
            cells.append(status)
        }
        return Section(id: "device", cells: cells)
    }

    /// The system's name left as it was is stored empty, so that renaming the device still renames it here.
    private func saveName() {
        let typed = name.field.text ?? ""
        let isSystemName = typed.trimmingCharacters(in: .whitespaces) == RemoteDeviceIdentity.systemName
        let chosen = isSystemName ? "" : typed
        guard chosen != (RemoteDeviceIdentity.chosenName ?? "") else { return }
        model.setName(chosen)
    }

    private func show(_ text: String, isProblem: Bool, in cell: SettingsCell) {
        cell.value = text
        cell.valueLabel.textColor = isProblem ? .systemRed : .secondaryLabel
    }

    // MARK: - Devices that may open terminals here

    private func authorizedDevices() -> Section {
        var cells: [UITableViewCell] = model.status.devices.map { device in
            let cell = deviceCell("authorized " + device.id) { SettingsCell(verbatim: "") }
            cell.titleLabel.text = device.name
            cell.detail = RemoteDeviceText.lastSeenText(device)
            cell.onRemove = { [weak self] in self?.model.revoke(device) }
            return cell
        }
        if model.isEnabled {
            pairNew.isEnabled = model.status.state == .listening
            cells.append(pairNew)
        }
        return Section(id: "authorized", header: String(localized: "Authorized Devices"), cells: cells)
    }

    private func showPairingCode() {
        guard !isBeginningPairing else { return }
        isBeginningPairing = true
        Task { [weak self, model] in
            await model.beginPairing()
            guard let self else { return }
            isBeginningPairing = false
            guard view.window != nil, presentedViewController == nil else {
                // The page was left or covered while the code was on its way: nobody would see it.
                model.endPairing()
                return
            }
            present(UINavigationController(rootViewController: RemotePairingCodeController(model: model)), animated: true)
        }
    }

    // MARK: - Relay

    private func relaySection(_ relay: RelayConfiguration) -> Section {
        relayName.value = relay.name
        relayAddress.value = relay.endpointDescription
        var cells: [UITableViewCell] = [relayName, relayAddress]
        if let status = RelayStatusText.describe(model.status, directory: directory) {
            show(status.text, isProblem: status.isProblem, in: relayStatus)
            cells.append(relayStatus)
        }
        cells.append(removeRelay)
        return Section(id: "relay", header: String(localized: "Relay"), cells: cells)
    }

    private func confirmRelayRemoval() {
        let question = UIAlertController(
            title: String(localized: "Remove the relay?"),
            message: String(localized: "Devices that are not on the same network can no longer reach each other."),
            preferredStyle: .actionSheet
        )
        question.addAction(UIAlertAction(title: String(localized: "Remove Relay"), style: .destructive) { _ in
            RelayConfigurationStore.remove()
        })
        question.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        question.popoverPresentationController?.sourceView = removeRelay
        question.popoverPresentationController?.sourceRect = removeRelay.bounds
        present(question, animated: true)
    }

    // MARK: - Devices this one can open terminals on

    private func row(for host: PairedRemoteHost) -> SettingsCell {
        let cell = deviceCell("paired " + host.id) {
            let cell = link(verbatim: "") { RemoteHostDetailController(hostID: host.id) }
            cell.detailLabel.textColor = .systemOrange
            return cell
        }
        cell.titleLabel.attributedText = Self.title(host.displayName, address: directory.address(of: host))
        cell.detail = directory.mismatchedVersion(of: host.id).map { RemoteVersionText.needsUpdate(theirs: $0) }
        let place = RemoteDeviceText.whereabouts(of: host.id, in: directory, sessions: sessions)
        cell.value = place.isEmpty ? nil : place
        return cell
    }

    private func row(for host: DiscoveredRemoteHost) -> SettingsCell {
        let cell = deviceCell("found " + host.id) {
            let cell = SettingsCell(verbatim: "")
            cell.value = String(localized: "Pair")
            cell.valueLabel.textColor = .tintColor
            return cell
        }
        cell.titleLabel.attributedText = Self.title(host.name, address: host.address)
        cell.detail = host.viaRelay ? String(localized: "Through relay") : nil
        cell.onSelect = { [weak self] in
            self?.present(
                UINavigationController(rootViewController: RemotePairDeviceController(host: host)),
                animated: true
            )
        }
        return cell
    }

    private func deviceCell(_ key: String, make: () -> SettingsCell) -> SettingsCell {
        if let cell = devices[key] {
            return cell
        }
        let cell = make()
        // The name gives way to the word at the end of its row.
        cell.wrapsValue = false
        cell.valueLabel.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        devices[key] = cell
        return cell
    }

    /// `name @address`, the address dimmed.
    private static func title(_ name: String, address: String?) -> NSAttributedString {
        let title = NSMutableAttributedString(string: name, attributes: [.foregroundColor: UIColor.label])
        if let address {
            title.append(NSAttributedString(
                string: " @\(address)",
                attributes: [.foregroundColor: UIColor.secondaryLabel]
            ))
        }
        return title
    }
}
