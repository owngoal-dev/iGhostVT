import Foundation
import Network
import XPC

// What RemoteDaemonLink and XPCDaemonTransport read from the rest of the
// app, reduced to the one loopback host this harness serves.

enum AppLog {
    enum Category: String {
        case transport
    }

    /// Lines are printed as they come with LINK_SWITCH_VERBOSE set; else the
    /// latest are kept for a check that fails (`printKept`).
    private static let isVerbose = ProcessInfo.processInfo.environment["LINK_SWITCH_VERBOSE"] != nil
    private static let start = Date()
    private static let kept = Locked<[String]>([])

    static func info(_ category: Category, _ line: @autoclosure () -> String) {
        say("\(category.rawValue): \(line())")
    }

    static func warning(_ category: Category, _ line: @autoclosure () -> String) {
        say("\(category.rawValue) warning: \(line())")
    }

    static func error(_ category: Category, _ line: @autoclosure () -> String) {
        say("\(category.rawValue) error: \(line())")
    }

    private static func say(_ line: String) {
        let line = "        \(String(format: "%7.3f", Date().timeIntervalSince(start))) \(line)"
        guard !isVerbose else {
            print(line)
            return
        }
        kept.mutate { $0 = $0.suffix(19) + [line] }
    }

    /// What the links and transports logged up to now and not yet printed.
    static func printKept() {
        var lines: [String] = []
        kept.mutate { swap(&$0, &lines) }
        for line in lines {
            print(line)
        }
    }
}

enum AppEdition {
    static let isRemoteOnly = true
}

enum RemoteDeviceIdentity {
    static let deviceName = "link-switch"
}

enum NetworkPathWatcher {
    static let pathDidChange = Notification.Name("link-switch.network-path-changed")
    static let isSatisfiedKey = "isSatisfied"
    static let isExpensiveKey = "isExpensive"
    static let network: String? = "link-switch"
}

/// The paired host and where it listens; set before a link is made.
enum LoopbackHost {
    nonisolated(unsafe) static var paired: PairedRemoteHost?
    nonisolated(unsafe) static var endpoint: NWEndpoint?
}

enum PairedRemoteHostStore {
    static let didChange = Notification.Name("link-switch.paired-hosts-changed")
    /// How often a host was noted as reached.
    static let reached = Locked(0)

    /// Where `RemotePathMemory` keeps its file: the harness's own, removed
    /// as it ends.
    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("link-switch-\(getpid())", isDirectory: true)

    static func host(id: String) -> PairedRemoteHost? {
        LoopbackHost.paired.flatMap { $0.id == id ? $0 : nil }
    }

    static func noteReached(_: NWConnection, forHostID _: String, viaRelay _: Bool) {
        reached.mutate { $0 += 1 }
    }
}

enum RemoteHostDirectory {
    static let hostsResolved = Notification.Name("link-switch.remote-hosts-resolved")
    static let hostIDsKey = "hostIDs"

    static func endpoint(forHostID _: String) -> NWEndpoint? {
        LoopbackHost.endpoint
    }

    static func mismatchedVersion(ofHostID _: String) -> String? {
        nil
    }
}

enum RemoteHostVersions {
    static func note(_: xpc_object_t, fromHostID _: String) {}
}

/// Set by a case that starts a tab on the relay.
enum RelayConfigurationStore {
    static let didChange = Notification.Name("link-switch.relay-changed")
    nonisolated(unsafe) static var current: RelayConfiguration?
}

enum RemoteVersionText {
    static func mismatch(theirs: String, name _: String?) -> String {
        "the host runs \(theirs)"
    }
}
