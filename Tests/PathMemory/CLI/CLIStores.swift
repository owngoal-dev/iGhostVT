import Foundation

// What RemoteDaemonClient reads from the rest of ighostvt-cli: the shared
// directory, here the check's own, and the relay it is given.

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
