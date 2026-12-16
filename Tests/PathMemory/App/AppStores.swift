import Foundation
import Network
import XPC

// What RemoteDaemonLink and RemotePathMemory read from the rest of the app,
// reduced to the one paired host this check dials and a network it names.

enum AppLog {
    enum Category: String {
        case transport
    }

    /// Printed only with PATH_MEMORY_VERBOSE set.
    private static let isVerbose = ProcessInfo.processInfo.environment["PATH_MEMORY_VERBOSE"] != nil
    private static let start = Date()

    static func info(_ category: Category, _ line: @autoclosure () -> String) {
        say("\(category.rawValue): \(line())")
    }

    static func warning(_ category: Category, _ line: @autoclosure () -> String) {
        say("\(category.rawValue) warning: \(line())")
    }

    static func error(_ category: Category, _ line: @autoclosure () -> String) {
        say("\(category.rawValue) error: \(line())")
    }

    private static func say(_ line: @autoclosure () -> String) {
        guard isVerbose else { return }
        print("        \(String(format: "%7.3f", Date().timeIntervalSince(start))) \(line())")
    }
}

enum AppEdition {
    static let isRemoteOnly = true
}

enum RemoteDeviceIdentity {
    static let deviceName = "path-memory"
}

enum NetworkPathWatcher {
    static let pathDidChange = Notification.Name("path-memory.network-path-changed")
    static let isSatisfiedKey = "isSatisfied"
    static let isExpensiveKey = "isExpensive"
    /// The network the device is on, as the check says.
    nonisolated(unsafe) static var network: String?
}

/// The paired host, and what Bonjour sees of it; set before a link is made.
enum Lab {
    nonisolated(unsafe) static var paired: PairedRemoteHost?
    nonisolated(unsafe) static var bonjour: NWEndpoint?
}

enum PairedRemoteHostStore {
    static let didChange = Notification.Name("path-memory.paired-hosts-changed")

    /// Where `RemotePathMemory` keeps its file; set before a link is made.
    nonisolated(unsafe) static var directory: URL!

    static func host(id: String) -> PairedRemoteHost? {
        Lab.paired.flatMap { $0.id == id ? $0 : nil }
    }

    static func noteReached(_: NWConnection, forHostID _: String, viaRelay _: Bool) {}
}

enum RemoteHostDirectory {
    static let hostsResolved = Notification.Name("path-memory.remote-hosts-resolved")
    static let hostIDsKey = "hostIDs"

    static func endpoint(forHostID _: String) -> NWEndpoint? {
        Lab.bonjour
    }

    static func mismatchedVersion(ofHostID _: String) -> String? {
        nil
    }
}

enum RemoteHostVersions {
    static func note(_: xpc_object_t, fromHostID _: String) {}
}

enum RelayConfigurationStore {
    static let didChange = Notification.Name("path-memory.relay-changed")
    nonisolated(unsafe) static var current: RelayConfiguration?
}
