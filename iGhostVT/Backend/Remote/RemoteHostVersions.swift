import Combine
import Foundation
import XPC

/// In-memory cache of paired devices' installed versions and self-update capability, filled from `hello` replies or update probes.
@MainActor
final class RemoteHostVersions: ObservableObject {
    static let shared = RemoteHostVersions()

    struct Entry: Equatable {
        var version: String
        var updatesItself: Bool?
    }

    @Published private(set) var entries: [String: Entry] = [:]
    private var observer: NSObjectProtocol?
    private var probing: Set<String> = []

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: PairedRemoteHostStore.didChange,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let paired = Set(PairedRemoteHostStore.hosts.map(\.id))
                for hostID in self.entries.keys where !paired.contains(hostID) {
                    self.entries.removeValue(forKey: hostID)
                }
            }
        }
    }

    nonisolated static func note(_ reply: xpc_object_t, fromHostID hostID: String) {
        guard XPCWire.replyCode(of: reply) == .success,
              let version = XPCWire.string(iGhostVTWireKey.installedVersion, in: reply),
              !version.isEmpty, version != RemoteAccess.unknownVersion
        else { return }
        let updatesItself: Bool? = xpc_dictionary_get_value(reply, iGhostVTWireKey.selfUpdating) == nil
            ? nil
            : xpc_dictionary_get_bool(reply, iGhostVTWireKey.selfUpdating)
        let entry = Entry(version: version, updatesItself: updatesItself)
        Task { @MainActor in
            shared.set(entry, forHostID: hostID)
        }
    }

    /// What an update found the host running, as it said it.
    func note(_ status: HostUpdateStatus, fromHostID hostID: String) {
        let version = status.installedVersion
        guard !status.isOtherLine, !version.isEmpty, version != RemoteAccess.unknownVersion else { return }
        var entry = entries[hostID] ?? Entry(version: version)
        entry.version = version
        switch status.state {
        case .unsupported:
            entry.updatesItself = false
        case .upToDate, .available, .downloading, .verifying, .installing, .installed:
            // Only a Mac that updates itself gets this far.
            entry.updatesItself = true
        case .idle, .checking, .failed:
            break
        }
        set(entry, forHostID: hostID)
    }

    /// Probes hosts that haven't reported a version via `hello` yet.
    func probe(_ hostIDs: [String]) {
        for hostID in hostIDs where entries[hostID] == nil && !probing.contains(hostID) {
            probing.insert(hostID)
            Task {
                let status = await HostUpdateClient.ask(at: .remote(hostID: hostID), timeout: 10)
                probing.remove(hostID)
                guard entries[hostID] == nil, let status else { return }
                note(status, fromHostID: hostID)
            }
        }
    }

    private func set(_ entry: Entry, forHostID hostID: String) {
        guard PairedRemoteHostStore.host(id: hostID) != nil, entries[hostID] != entry else { return }
        entries[hostID] = entry
    }
}
