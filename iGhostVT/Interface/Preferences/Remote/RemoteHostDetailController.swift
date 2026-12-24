//
//  RemoteHostDetailController.swift
//  iGhostVT
//

import UIKit

/// One paired device: rename, update or forget it. Empty once the device is forgotten.
final class RemoteHostDetailController: SettingsPageController {
    private let hostID: String
    private let directory = RemoteHostDirectory.shared
    private let versions = RemoteHostVersions.shared

    private let nickname = SettingsFieldCell(label: "Name")
    private let version = SettingsCell("Version")
    private let lastConnected = SettingsCell("Last Connected")
    private let address = SettingsCell("Address")
    private lazy var update = SettingsButtonCell("Check for Update") { [weak self] in
        guard let self else { return }
        HostUpdateFlow.run(endpoint: .remote(hostID: hostID), in: view.window)
    }

    private lazy var forget = SettingsButtonCell("Forget This Device", isDestructive: true) { [weak self] in
        guard let self, let host else { return }
        RemoteDeviceText.confirmForget(host, in: view.window) { [weak self] in
            self?.navigationController?.popViewController(animated: true)
        }
    }

    private var host: PairedRemoteHost? {
        directory.paired.first { $0.id == hostID }
    }

    init(hostID: String) {
        self.hostID = hostID
        super.init(title: "")
        address.wrapsValue = true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        nickname.field.text = host?.nickname
        nickname.onCommit = { [weak self] in self?.saveNickname() }
        follow(directory)
        follow(versions)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        versions.probe([hostID])
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        saveNickname()
    }

    private func saveNickname() {
        let typed = nickname.field.text ?? ""
        guard let host, typed != (host.nickname ?? "") else { return }
        PairedRemoteHostStore.setNickname(typed, forHostID: hostID)
    }

    override func makeSections() -> [Section] {
        navigationItem.title = host?.displayName ?? ""
        guard let host else { return [] }
        nickname.field.placeholder = host.name
        version.value = versions.entries[hostID]?.version
        lastConnected.value = host.lastSeen.map {
            RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: Date())
        }
        address.value = host.lastAddress
        let facts = [version, lastConnected, address].filter { $0.value != nil }

        var sections = [Section(
            id: "name",
            header: String(localized: "Name"),
            footer: String(localized: "Leave this empty to use the name set on the device."),
            cells: [nickname]
        )]
        if !facts.isEmpty {
            sections.append(Section(id: "facts", cells: facts))
        }
        sections.append(Section(
            id: "update",
            footer: String(
                localized: "A Mac installs the latest iGhostVT on its own and restarts it. A jailbroken device updates through its package manager."
            ),
            cells: [update]
        ))
        sections.append(Section(
            id: "forget",
            footer: String(localized: "To connect again, pair it again."),
            cells: [forget]
        ))
        return sections
    }
}
