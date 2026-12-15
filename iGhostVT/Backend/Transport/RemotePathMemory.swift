import Foundation

/// The app's side of `RemotePathFile`: the file beside the paired hosts,
/// which `ighostvt-cli` reads and writes too, and the network the device
/// is on (`NetworkPathWatcher`). A link takes `network` once, as it plans
/// its paths, and passes it back with what it learned.
enum RemotePathMemory {
    /// Nil before the first path report, and with no network.
    static var network: String? {
        NetworkPathWatcher.network
    }

    static func relayLeads(to host: PairedRemoteHost, on network: String?) -> Bool {
        RemotePathFile.relayLeads(to: host, on: network, at: url)
    }

    /// Kept only while the device is still on the network the link planned
    /// on: a failure while it moves says nothing of either.
    static func noteDirectFailed(to host: PairedRemoteHost, on network: String?) {
        guard network != nil, network == Self.network else { return }
        RemotePathFile.noteDirectFailed(to: host, on: network, at: url)
    }

    static func noteDirectAnswered(to host: PairedRemoteHost, on network: String?) {
        guard network != nil, network == Self.network else { return }
        RemotePathFile.noteDirectAnswered(to: host, on: network, at: url)
    }

    private static var url: URL {
        PairedRemoteHostStore.directory.appendingPathComponent(RemotePathFile.fileName)
    }
}
