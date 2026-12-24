//
//  AuthorizedDevicesSheet.swift
//  iGhostVT
//

import AppKit
import Combine

/// The devices that may open terminals on this Mac. With remote access off they stay listed, dimmed.
final class AuthorizedDevicesSheet: DeviceSheet {
    private let model: RemoteAccessModel
    private var pair: SettingsButton?
    private let spinner = NSProgressIndicator()
    private var refreshButton: SettingsButton?
    private var isStartingPairing = false
    private var changes: AnyCancellable?

    init(_ model: RemoteAccessModel) {
        self.model = model
        super.init(
            title: "Authorized Devices",
            list: DeviceListView(allowsMultipleSelection: false) { AuthorizedDeviceCell() },
        )
    }

    override func loadView() {
        list.emptyText = String(localized: "Pair a device to let it open terminals here.")
        list.configure = { [weak self] cell, id in
            guard let self, let device = model.status.devices.first(where: { $0.id == id }) else { return }
            (cell as? AuthorizedDeviceCell)?.show(device, isEnabled: model.isEnabled) { [weak self] in
                self?.remove(device)
            }
        }
        list.menuItems = { [weak self] id in
            guard let self, let device = model.status.devices.first(where: { $0.id == id }) else { return [] }
            return [ActionMenuItem(String(localized: "Remove")) { [weak self] in self?.remove(device) }]
        }
        view = makePage(listBar: makeBar())
        update()
        changes = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.update() }
    }

    private func update() {
        list.isEnabled = model.isEnabled
        list.show(model.status.devices.enumerated().map { .device(id: $1.id, index: $0) })
        pair?.isEnabled = model.isEnabled && model.status.state == .listening
        refreshButton?.isEnabled = model.isEnabled
    }

    private func remove(_ device: RemoteAccessStatus.Device) {
        list.deselectAll()
        model.revoke(device)
    }

    private func makeBar() -> NSView {
        let size = NSSize(width: 17, height: 14)
        let pair = SettingsButton.icon("plus", "Pair New Device…", size: size) { [weak self] in self?.beginPairing() }
        let refresh = SettingsButton.icon("arrow.clockwise", "Refresh", size: size) { [weak self] in self?.refresh() }
        self.pair = pair
        refreshButton = refresh
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        for button in [pair, refresh] {
            button.contentTintColor = .labelColor
        }
        // The spinner takes the symbol's place in it.
        spinner.translatesAutoresizingMaskIntoConstraints = false
        let bar = FilledView(SettingsTableFrame.stripe(1))
        let line = SettingsForm.separator()
        for view in [line, pair, refresh, spinner] {
            view.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 23),
            line.topAnchor.constraint(equalTo: bar.topAnchor),
            line.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            pair.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: DS.Padding.xs),
            pair.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            refresh.leadingAnchor.constraint(equalTo: pair.trailingAnchor),
            refresh.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: refresh.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: refresh.centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: size.height),
            spinner.heightAnchor.constraint(equalToConstant: size.height),
        ])
        return bar
    }

    private func beginPairing() {
        guard !isStartingPairing else { return }
        isStartingPairing = true
        Task {
            await model.beginPairing()
            isStartingPairing = false
            guard let pair, pair.window != nil else {
                // Nobody is left to read the code out.
                model.endPairing()
                return
            }
            PairingCodePopover(model).show(at: pair.bounds, of: pair, edge: .maxY)
        }
    }

    /// The list stays until the new one is here.
    private func refresh() {
        refreshButton?.isHidden = true
        spinner.startAnimation(nil)
        Task {
            async let status: Void = model.refresh()
            await RemoteHostDirectory.shared.refresh()
            await status
            spinner.stopAnimation(nil)
            refreshButton?.isHidden = false
        }
    }
}

private final class AuthorizedDeviceCell: DeviceCell {
    private let lastSeen = StyledLabel(.detail)
    private var onRemove: () -> Void = {}
    private lazy var trash = SettingsButton.icon("trash", "Remove", size: DeviceCell.iconSize) { [weak self] in
        self?.onRemove()
    }

    init() {
        let accessory = NSStackView()
        super.init(details: lastSeen, accessory: accessory)
        accessory.addArrangedSubview(trash)
    }

    func show(_ device: RemoteAccessStatus.Device, isEnabled: Bool, onRemove: @escaping () -> Void) {
        self.onRemove = onRemove
        trash.isEnabled = isEnabled
        lastSeen.stringValue = RemoteDeviceText.lastSeenText(device)
        show(name: device.name, address: nil)
    }

    override func tint() {
        super.tint()
        lastSeen.textColor = dimColor
        trash.contentTintColor = isSelected ? .white : .secondaryLabelColor
    }
}
