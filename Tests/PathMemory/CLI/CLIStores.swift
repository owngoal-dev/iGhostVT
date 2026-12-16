import Foundation
import Network

// What RemoteDaemonClient reads from the rest of ighostvt-cli: the shared
// directory, here the check's own, the relay it is given, and where Bonjour
// sees the host. Nothing is browsed or advertised on the network.

enum AppFiles {
    nonisolated(unsafe) static var directory: URL!
    nonisolated(unsafe) static var relayConfiguration: RelayConfiguration?

    static var pairedHostsURL: URL {
        directory.appendingPathComponent(PairedHostFile.fileName)
    }

    static func relay() -> RelayConfiguration? {
        relayConfiguration
    }

    static func deviceName() -> String? {
        nil
    }

    static func requireUser() throws {}
}

enum HostSelector {
    static func resolve(_: String, in hosts: [PairedRemoteHost]) throws -> PairedRemoteHost {
        hosts[0]
    }
}

final class HostBrowser {
    /// Where Bonjour sees the host; nil when it does not.
    nonisolated(unsafe) static var endpoint: NWEndpoint?

    init(hostID _: String, queue: DispatchQueue, found: @escaping (NWEndpoint) -> Void) {
        guard let endpoint = Self.endpoint else { return }
        queue.async { found(endpoint) }
    }

    func cancel() {}
}
