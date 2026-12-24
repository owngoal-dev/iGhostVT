import SwiftUI

#if !targetEnvironment(macCatalyst)
    /// Host, relay, and paired/nearby device settings for iPhone and iPad.
    struct RemoteAccessView: View {
        @StateObject private var model = RemoteAccessModel()
        @ObservedObject private var directory = RemoteHostDirectory.shared
        @ObservedObject private var sessions = RemoteSessionCatalog.shared

        @State private var isShowingPairingCode = false
        @State private var pairingHost: DiscoveredRemoteHost?
        @State private var name = RemoteDeviceIdentity.chosenName ?? ""
        @FocusState private var isEditingName: Bool
        @State private var isConfirmingRelayRemoval = false

        var body: some View {
            Form {
                thisDeviceSection
                // Ghost Remote has no host daemon; keep paired devices visible when disabled so they stay removable.
                if !AppEdition.isRemoteOnly, model.isEnabled || !model.status.devices.isEmpty {
                    allowedDevicesSection
                }
                if let relay = directory.relay {
                    relaySection(relay)
                }
                yourDevicesSection
            }
            .animation(DS.Motion.smooth, value: model.isEnabled)
            .refreshable {
                async let status: Void = model.refresh()
                await directory.refresh()
                await status
            }
            .navigationTitle("Remote Access")
            // Explicit inline mode avoids a large title when pushed as the sheet opens.
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                model.appear()
                directory.start()
                RelayImport.remoteAccessOnScreen += 1
            }
            .onDisappear {
                saveName()
                model.disappear()
                RelayImport.remoteAccessOnScreen -= 1
            }
            .sheet(isPresented: $isShowingPairingCode) {
                RemotePairingCodeView(model: model)
            }
            .sheet(item: $pairingHost) { host in
                RemotePairDeviceView(host: host)
            }
        }

        // MARK: - This device

        private var thisDeviceSection: some View {
            Section {
                HStack(spacing: DS.Padding.m) {
                    Text("Name")
                        .onTapGesture { isEditingName = true }
                    TextField(RemoteDeviceIdentity.systemName, text: $name)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: .infinity)
                        .disableAutocorrection(true)
                        .focused($isEditingName)
                        .onSubmit(saveName)
                }
                .onChange(of: isEditingName) { editing in
                    if editing, name.isEmpty {
                        name = RemoteDeviceIdentity.systemName
                    }
                }
                if !AppEdition.isRemoteOnly {
                    Toggle("Allow Remote Access", isOn: Binding(
                        get: { model.isEnabled },
                        set: { model.setEnabled($0) },
                    ))
                    .disabled(!model.hasLoaded || model.status.isUnavailable)
                    if let problem = Self.problem(model) {
                        SettingsValueRow(title: "Status", value: problem, isWarning: true)
                    }
                }
            }
        }

        /// Saving the unmodified system name stores empty so it continues following device renames.
        private func saveName() {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            let chosen = trimmed == RemoteDeviceIdentity.systemName ? "" : name
            guard chosen != (RemoteDeviceIdentity.chosenName ?? "") else { return }
            model.setName(chosen)
        }

        // MARK: - Relay

        private func relaySection(_ relay: RelayConfiguration) -> some View {
            Section {
                SettingsValueRow(title: "Relay", value: relay.name)
                SettingsValueRow(title: "Address", value: relay.endpointDescription)
                if let status = RelayStatusText.describe(model.status, directory: directory) {
                    SettingsValueRow(title: "Status", value: status.text, isWarning: status.isProblem)
                }
                Button("Remove Relay", role: .destructive) {
                    isConfirmingRelayRemoval = true
                }
                .confirmationDialog(
                    "Remove the relay?",
                    isPresented: $isConfirmingRelayRemoval,
                    titleVisibility: .visible,
                ) {
                    Button("Remove Relay", role: .destructive) {
                        RelayConfigurationStore.remove()
                    }
                } message: {
                    Text("Devices that are not on the same network can no longer reach each other.")
                }
            } header: {
                Text("Relay")
                    .font(DS.Font.caption)
            }
        }

        private var allowedDevicesSection: some View {
            Section {
                ForEach(model.status.devices) { device in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name)
                        Text(Self.lastSeenText(device))
                            .font(DS.Font.detail)
                            .foregroundColor(.secondary)
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            model.revoke(device)
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets {
                        model.revoke(model.status.devices[index])
                    }
                }
                if model.isEnabled {
                    Button("Pair New Device…") {
                        Task {
                            await model.beginPairing()
                            isShowingPairingCode = true
                        }
                    }
                    .disabled(model.status.state != .listening)
                }
            } header: {
                Text("Authorized Devices")
                    .font(DS.Font.caption)
            }
        }

        // MARK: - Other devices

        @ViewBuilder
        private var yourDevicesSection: some View {
            let unpaired = directory.unpairedNearby + directory.unpairedAtRelay
            if !directory.paired.isEmpty {
                Section {
                    ForEach(directory.paired) { host in
                        NavigationLink {
                            RemoteHostDetailView(hostID: host.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    DeviceNameText(name: host.displayName, address: directory.address(of: host))
                                    if let theirs = directory.mismatchedVersion(of: host.id) {
                                        Text(RemoteVersionText.needsUpdate(theirs: theirs))
                                            .font(DS.Font.detail)
                                            .foregroundColor(.orange)
                                    }
                                }
                                Spacer()
                                Text(Self.whereabouts(of: host.id, in: directory, sessions: sessions))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Accessible Devices")
                        .font(DS.Font.caption)
                }
            } else if unpaired.isEmpty {
                Section {
                    Text(Self.emptyDirectoryMessage(hasRelay: directory.relay != nil))
                        .foregroundColor(.secondary)
                }
            }
            if !unpaired.isEmpty {
                Section {
                    ForEach(unpaired) { host in
                        Button {
                            pairingHost = host
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    DeviceNameText(name: host.name, address: host.address)
                                        .foregroundColor(.primary)
                                    if host.viaRelay {
                                        Text("Through relay")
                                            .font(DS.Font.detail)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
                                Text("Pair")
                            }
                        }
                    }
                } header: {
                    Text("Other Devices")
                        .font(DS.Font.caption)
                }
            }
        }
    }
#else
    @MainActor
    enum RemoteAccessView {}
#endif

@MainActor
extension RemoteAccessView {
    /// Host-side error message, or nil when healthy.
    static func problem(_ model: RemoteAccessModel) -> String? {
        if model.status.isUnavailable {
            return String(localized: "Terminal helper is not running")
        }
        guard model.isEnabled, model.status.state == .failed else { return nil }
        return model.status.failureMessage ?? String(localized: "Unable to start")
    }

    static func lastSeenText(_ device: RemoteAccessStatus.Device) -> String {
        guard let lastSeen = device.lastSeen else {
            return String(localized: "Not connected yet")
        }
        let relative = RelativeDateTimeFormatter().localizedString(for: lastSeen, relativeTo: Date())
        return String.localizedStringWithFormat(
            NSLocalizedString("Connected %@", comment: "%@ is a relative time, such as “5 minutes ago”"),
            relative,
        )
    }

    static func whereabouts(
        of hostID: String,
        in directory: RemoteHostDirectory,
        sessions: RemoteSessionCatalog,
    ) -> String {
        if directory.isDiscovered(hostID) {
            return String(localized: "Nearby")
        }
        if directory.isAtRelay(hostID) {
            return String(localized: "Relay")
        }
        return RemoteSessionCatalog.statusText(sessions.listing(of: hostID)) ?? ""
    }

    static func emptyDirectoryMessage(hasRelay: Bool) -> LocalizedStringKey {
        hasRelay
            ? "Devices on this network or at the relay with remote access on appear here."
            : "Devices on this network with remote access on appear here."
    }

    static func confirmForget(
        _ host: PairedRemoteHost,
        in window: UIWindow?,
        onForget: @escaping () -> Void,
    ) {
        AlertViewController(
            title: "Forget “\(host.displayName)”?",
            message: "To connect again, pair it again.",
            actions: [
                AlertAction("Cancel"),
                AlertAction("Forget", kind: .highlighted) {
                    PairedRemoteHostStore.remove(id: host.id)
                    onForget()
                },
            ],
        ).present(in: window)
    }
}

/// Formats a device as `name @address` with the address dimmed.
struct DeviceNameText: View {
    let name: String
    let address: String?
    var addressColor: Color = .secondary

    var body: some View {
        if let address {
            Text(verbatim: name) + Text(verbatim: " @\(address)").foregroundColor(addressColor)
        } else {
            Text(verbatim: name)
        }
    }
}
