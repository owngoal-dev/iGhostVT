import SwiftUI

#if !targetEnvironment(macCatalyst)
    /// One paired device: rename, update, or forget it.
    struct RemoteHostDetailView: View {
        let hostID: String
        @ObservedObject private var directory = RemoteHostDirectory.shared
        @ObservedObject private var versions = RemoteHostVersions.shared
        @Environment(\.dismiss) private var dismiss

        @State private var nickname = ""
        @State private var window: UIWindow?

        private var host: PairedRemoteHost? {
            directory.paired.first { $0.id == hostID }
        }

        var body: some View {
            Form {
                if let host {
                    Section {
                        TextField(host.name, text: $nickname)
                            .disableAutocorrection(true)
                            .onSubmit(saveNickname)
                    } header: {
                        Text("Name")
                            .font(DS.Font.caption)
                    } footer: {
                        Text("Leave this empty to use the name set on the device.")
                            .font(DS.Font.detail)
                    }
                    let version = versions.entries[hostID]?.version
                    if host.lastSeen != nil || host.lastAddress != nil || version != nil {
                        Section {
                            if let version {
                                SettingsValueRow(title: "Version", value: version)
                            }
                            if let lastSeen = host.lastSeen {
                                SettingsValueRow(
                                    title: "Last Connected",
                                    value: RelativeDateTimeFormatter().localizedString(
                                        for: lastSeen,
                                        relativeTo: Date()
                                    ),
                                )
                            }
                            if let address = host.lastAddress {
                                SettingsValueRow(title: "Address", value: address)
                            }
                        }
                    }
                    Section {
                        Button("Check for Update") {
                            HostUpdateFlow.run(endpoint: .remote(hostID: hostID), in: window)
                        }
                    } footer: {
                        Text("A Mac installs the latest iGhostVT on its own and restarts it. A jailbroken device updates through its package manager.")
                            .font(DS.Font.detail)
                    }
                    Section {
                        Button("Forget This Device", role: .destructive) {
                            RemoteAccessView.confirmForget(host, in: window) { dismiss() }
                        }
                    } footer: {
                        Text("To connect again, pair it again.")
                            .font(DS.Font.detail)
                    }
                }
            }
            .navigationTitle(host?.displayName ?? "")
            .onAppear {
                nickname = host?.nickname ?? ""
                versions.probe([hostID])
            }
            .onDisappear(perform: saveNickname)
            .background(WindowReader(window: $window))
        }

        private func saveNickname() {
            guard host != nil, nickname != (host?.nickname ?? "") else { return }
            PairedRemoteHostStore.setNickname(nickname, forHostID: hostID)
        }
    }
#endif
