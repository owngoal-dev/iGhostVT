//
//  AccessibleDevicesSheet.swift
//  iGhostVT
//

import AppKit
import Combine

/// The devices this Mac opens terminals on, and under them the ones it could be paired with.
final class AccessibleDevicesSheet: DeviceSheet {
    private let directory = RemoteHostDirectory.shared
    private let sessions = RemoteSessionCatalog.shared
    private let versions = RemoteHostVersions.shared
    private let updates = HostUpdateBatch.shared
    private var devices: [String: AccessibleDevice] = [:]
    /// The pairing popover up now. It points at the row, which changes groups once the device is paired.
    private weak var pairing: PairDevicePopover?
    private let hint = StyledLabel(.detail, color: .secondaryLabelColor)
    private lazy var checkForUpdates = SettingsButton.push("Check for Updates") { [weak self] in
        guard let self else { return }
        updates.update(updatableSelection, in: settingsWindow)
    }

    private var changes: AnyCancellable?

    init() {
        super.init(
            title: "Accessible Devices",
            list: DeviceListView(allowsMultipleSelection: true) { AccessibleDeviceCell() },
        )
    }

    override func loadView() {
        hint.stringValue = String(localized: "Hold ⌘ or ⇧ to select more than one device.")
        list.configure = { [weak self] cell, id in self?.configure(cell, id) }
        list.onSelectionChange = { [weak self] in self?.updateFooter() }
        view = makePage(footer: [hint, checkForUpdates])
        update()
        changes = Publishers.Merge4(
            directory.objectWillChange,
            sessions.objectWillChange,
            versions.objectWillChange,
            updates.objectWillChange,
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.update() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        versions.probe(directory.paired.map(\.id))
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        updates.clearSettled()
    }

    /// Asked for there, a question still finds a window once this sheet is closed.
    private var settingsWindow: NSWindow? {
        view.window?.sheetParent ?? view.window
    }

    // MARK: - Content

    private func update() {
        let paired = directory.paired.map { host in
            AccessibleDevice(
                id: host.id,
                name: host.displayName,
                address: directory.address(of: host),
                detail: directory.mismatchedVersion(of: host.id).map(RemoteVersionText.needsUpdate(theirs:))
                    ?? RemoteDeviceText.whereabouts(of: host.id, in: directory, sessions: sessions),
                host: .paired(host),
            )
        }
        let others = (directory.unpairedNearby + directory.unpairedAtRelay).map { host in
            AccessibleDevice(
                id: host.id,
                name: host.name,
                address: host.address,
                detail: host.viaRelay ? String(localized: "Through relay") : "",
                host: .other(host),
            )
        }
        devices = Dictionary((paired + others).map { ($0.id, $0) }) { first, _ in first }
        var rows = paired.enumerated().map { DeviceListView.Row.device(id: $1.id, index: $0) }
        if !others.isEmpty {
            rows.append(.title(String(localized: "Other Devices")))
            rows += others.enumerated().map { .device(id: $1.id, index: $0) }
        }
        list.emptyText = RemoteDeviceText.emptyDirectoryMessage(hasRelay: directory.relay != nil)
        list.show(rows)
        updateFooter()
        if let pairing, let anchor = list.anchor(of: pairing.hostID) {
            pairing.move(to: anchor.rect)
        }
    }

    private func updateFooter() {
        hint.isHidden = directory.paired.count < 2
        checkForUpdates.isHidden = updatableSelection.isEmpty || updates.isAsking
    }

    private var updatableSelection: [String] {
        let selected = Set(list.selectedIDs)
        return directory.paired.map(\.id).filter { selected.contains($0) && updates.phases[$0]?.isBusy != true }
    }

    private func configure(_ cell: DeviceCell, _ id: String) {
        guard let cell = cell as? AccessibleDeviceCell, let device = devices[id] else { return }
        let phase = updates.phases[id]
        cell.onPair = { [weak self] host in self?.pair(with: host) }
        cell.onRename = { button, host in
            RenameDevicePopover(host).show(at: button.bounds, of: button, edge: .maxY)
        }
        cell.onUpdate = { [weak self] in
            guard let self else { return }
            updates.update([id], in: settingsWindow)
        }
        cell.onForget = { [weak self] host in
            RemoteDeviceText.confirmForget(host, in: self?.view.window) {}
        }
        cell.show(
            device,
            version: versions.entries[id],
            phase: phase,
            canUpdate: phase?.isBusy != true && !updates.isAsking,
        )
    }

    private func pair(with host: DiscoveredRemoteHost) {
        guard let anchor = list.anchor(of: host.id) else { return }
        let popover = PairDevicePopover(host)
        pairing = popover
        popover.show(at: anchor.rect, of: anchor.view, edge: .maxX)
    }
}

private struct AccessibleDevice {
    enum Host {
        case paired(PairedRemoteHost)
        case other(DiscoveredRemoteHost)
    }

    /// The host's id, the same before and after it pairs.
    let id: String
    let name: String
    let address: String?
    let detail: String
    let host: Host
}

private final class AccessibleDeviceCell: DeviceCell {
    var onPair: (DiscoveredRemoteHost) -> Void = { _ in }
    var onRename: (NSView, PairedRemoteHost) -> Void = { _, _ in }
    var onUpdate: () -> Void = {}
    var onForget: (PairedRemoteHost) -> Void = { _ in }

    private var host: AccessibleDevice.Host?
    private let detail = StyledLabel(.detail)
    private let phaseView = UpdatePhaseView()
    private let versionView = HostVersionView()

    private lazy var rename: SettingsButton = .icon("pencil", "Rename", size: DeviceCell.iconSize) { [weak self] in
        guard let self, case let .paired(host) = host else { return }
        onRename(rename, host)
    }

    private lazy var update = SettingsButton.icon(
        "icloud.and.arrow.up",
        "Check for Update",
        size: DeviceCell.iconSize,
    ) { [weak self] in self?.onUpdate() }

    private lazy var forget = SettingsButton.icon("trash", "Forget", size: DeviceCell.iconSize) { [weak self] in
        guard let self, case let .paired(host) = host else { return }
        onForget(host)
    }

    private lazy var pair = SettingsButton.link("Pair") { [weak self] in
        guard let self, case let .other(host) = host else { return }
        onPair(host)
    }

    init() {
        let details = NSStackView(views: [detail, phaseView, versionView])
        details.spacing = DS.Padding.s
        let accessory = NSStackView()
        super.init(details: details, accessory: accessory)
        accessory.setViews([rename, update, forget, pair], in: .trailing)
        accessory.spacing = DS.Padding.s
        // As wide for Pair as for three buttons, so the details line up in both groups.
        accessory.widthAnchor.constraint(
            greaterThanOrEqualToConstant: 3 * DeviceCell.iconSize.width + 2 * DS.Padding.s,
        ).isActive = true
        accessory.setHuggingPriority(.required, for: .horizontal)
    }

    func show(
        _ device: AccessibleDevice,
        version: RemoteHostVersions.Entry?,
        phase: HostUpdateBatch.Phase?,
        canUpdate: Bool,
    ) {
        host = device.host
        let isPaired = if case .paired = device.host {
            true
        } else {
            false
        }
        for button in [rename, update, forget] {
            button.isHidden = !isPaired
        }
        pair.isHidden = isPaired
        update.isEnabled = canUpdate
        // What an update is doing goes where the whereabouts were; the version keeps its column.
        detail.stringValue = device.detail
        detail.isHidden = phase != nil
        phaseView.isHidden = phase == nil
        phaseView.show(phase, hostName: device.name)
        versionView.entry = version
        show(name: device.name, address: device.address)
    }

    override func tint() {
        super.tint()
        detail.textColor = dimColor
        phaseView.isSelected = isSelected
        versionView.isSelected = isSelected
        for button in [rename, update, forget] {
            button.contentTintColor = isSelected ? .white : .secondaryLabelColor
        }
        pair.setLinkColor(isSelected ? .white : .controlAccentColor)
    }
}

/// The version a device runs, in a column of its own; marked when this Mac could update it.
private final class HostVersionView: NSStackView {
    var entry: RemoteHostVersions.Entry? {
        didSet { update() }
    }

    var isSelected = false {
        didSet { update() }
    }

    private let arrow = NSImageView()
    private let label = StyledLabel(.detail)

    init() {
        super.init(frame: .zero)
        arrow.image = NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: nil)
        arrow.symbolConfiguration = DS.symbolConfiguration(.detail)
        arrow.setAccessibilityElement(false)
        label.font = .monospacedDigitSystemFont(ofSize: DS.font(.detail).pointSize, weight: .regular)
        setViews([arrow, label], in: .trailing)
        spacing = 2
        widthAnchor.constraint(equalToConstant: 58).isActive = true
        update()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func update() {
        let isBehind = entry.map(isBehind) == true
        arrow.isHidden = !isBehind
        arrow.contentTintColor = isSelected ? .white : .controlAccentColor
        label.stringValue = entry?.version ?? ""
        label.textColor = isSelected
            ? .white.withAlphaComponent(0.75)
            : isBehind ? .controlAccentColor : .secondaryLabelColor
        label.setAccessibilityElement(entry != nil)
        label.setAccessibilityLabel(entry == nil ? nil : String(localized: "Version"))
    }

    /// A device that updates itself, or does not say, on an older release than this Mac's.
    private func isBehind(_ entry: RemoteHostVersions.Entry) -> Bool {
        guard entry.updatesItself != false, let installed = ReleaseVersion.installed else { return false }
        return ReleaseVersion.isVersion(installed.id, newerThan: entry.version)
    }
}
