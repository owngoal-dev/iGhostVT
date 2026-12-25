import Foundation
import Network

/// This device as a remote-access client: one id for every host it pairs
/// with, made once, and the name it introduces itself by.
enum RemoteDeviceIdentity {
    private static let key = "Remote.deviceID"

    static var deviceID: String {
        if let existing = UserDefaults.standard.string(forKey: key) {
            return existing
        }
        let made = UUID().uuidString
        UserDefaults.standard.set(made, forKey: key)
        return made
    }

    static let chosenNameKey = "Remote.deviceName"
    private static let systemNameKey = "Remote.systemDeviceName"

    /// Kept where a transport's queue can read it: UIDevice answers on the
    /// main thread only. Called as the app launches.
    @MainActor
    static func noteSystemName() {
        #if os(macOS)
            let assigned: String? = nil
        #else
            let assigned = UIDevice.current.name
        #endif
        UserDefaults.standard.set(
            RemoteAccess.sanitizedName(DeviceNaming.meaningful(assigned)),
            forKey: systemNameKey,
        )
    }

    /// The name the owner gave the device in Settings.
    static var systemName: String {
        UserDefaults.standard.string(forKey: systemNameKey) ?? RemoteAccess.sanitizedName("")
    }

    /// The name chosen in Remote Access, nil for the device's own.
    static var chosenName: String? {
        get { UserDefaults.standard.string(forKey: chosenNameKey) }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: chosenNameKey)
            } else {
                UserDefaults.standard.set(RemoteAccess.sanitizedName(trimmed), forKey: chosenNameKey)
            }
        }
    }

    /// What the other devices call this one: as a host it is advertised
    /// under it, as a client it pairs and connects under it.
    static var deviceName: String {
        chosenName ?? systemName
    }
}

/// Stores paired remote hosts (`PairedHostFile`, 0600) in Application Support and observes external CLI writes.
enum PairedRemoteHostStore {
    static let didChange = Notification.Name("\(AppEdition.identifierPrefix).pairedRemoteHostsDidChange")

    private static let file: PairedHostCache = {
        let file = PairedHostCache(url: fileURL) {
            AppLog.info(.transport, "paired hosts changed on disk")
            notify()
        }
        if file.knownHosts == nil {
            AppLog.error(.transport, "the paired hosts file is there, but cannot be read or is damaged")
        }
        return file
    }()

    static var hosts: [PairedRemoteHost] {
        file.hosts
    }

    /// Nil while the file does not tell who is paired (`PairedHostCache`).
    static var knownHosts: [PairedRemoteHost]? {
        file.knownHosts
    }

    /// The device may have been unlocked since the file was last looked at.
    static func recheck() {
        file.recheck()
    }

    static func host(id: String) -> PairedRemoteHost? {
        hosts.first { $0.id == id }
    }

    /// False when it could not be written: the pairing would not be there the next time.
    static func save(_ host: PairedRemoteHost) -> Bool {
        modify { hosts in
            hosts.removeAll { $0.id == host.id }
            hosts.append(host)
            return true
        }
    }

    /// The user named the host; nil or blank goes back to its own name.
    static func setNickname(_ nickname: String?, forHostID id: String) {
        let trimmed = nickname.map { RemoteAccess.sanitizedName($0) }
        let value = (nickname?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ? nil : trimmed
        update(id) { $0.nickname = value }
    }

    /// The host advertised itself under a new device name.
    static func syncName(_ name: String, forHostID id: String) {
        guard !name.isEmpty else { return }
        update(id) { $0.name = RemoteAccess.sanitizedName(name) }
    }

    private static func update(_ id: String, _ change: (inout PairedRemoteHost) -> Void) {
        modify { hosts in
            guard let index = hosts.firstIndex(where: { $0.id == id }) else { return false }
            var host = hosts[index]
            change(&host)
            guard host != hosts[index] else { return false }
            hosts[index] = host
            return true
        }
    }

    static func remove(id: String) {
        modify { hosts in
            let count = hosts.count
            hosts.removeAll { $0.id == id }
            return hosts.count != count
        }
    }

    /// Updates last-seen time and (for direct links only) remembered IPv4 address.
    static func noteReached(_ connection: NWConnection, forHostID id: String, viaRelay: Bool) {
        let address = viaRelay ? nil : rememberedAddress(of: connection, hostID: id)
        modify(announce: false) { hosts in
            guard let index = hosts.firstIndex(where: { $0.id == id }) else { return false }
            var host = hosts[index]
            host.lastAddress = address ?? host.lastAddress
            host.lastSeen = Date()
            guard host != hosts[index] else { return false }
            hosts[index] = host
            return true
        }
    }

    /// Prefers IPv4 (link-local/temporary IPv6 addresses are unstable); falls back to the host's advertised IPv4.
    static func rememberedAddress(of connection: NWConnection, hostID: String) -> String? {
        if case let .hostPort(host, _) = connection.currentPath?.remoteEndpoint,
           let address = RemoteNetwork.ipv4Description(host)
        {
            return address
        }
        return RemoteHostDirectory.advertisedAddress(forHostID: hostID)
    }

    /// Where the paired hosts are kept, and what else the app and
    /// `ighostvt-cli` share (`RemotePathFile`).
    static var directory: URL {
        fileURL.deletingLastPathComponent()
    }

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if os(macOS) || targetEnvironment(macCatalyst)
            // Unsandboxed on the Mac: Application Support is the user's own.
            return base.appendingPathComponent("iGhostVT/" + PairedHostFile.fileName)
        #else
            return base.appendingPathComponent(PairedHostFile.fileName)
        #endif
    }

    @discardableResult
    private static func modify(announce: Bool = true, _ change: (inout [PairedRemoteHost]) -> Bool) -> Bool {
        let url = file.url
        let changed = file.modify(
            failed: {
                AppLog.error(.transport, "could not save paired hosts to \(url.path)")
            },
            change
        )
        if changed, announce {
            notify()
        }
        return changed
    }

    private static func notify() {
        Task { @MainActor in
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
}
