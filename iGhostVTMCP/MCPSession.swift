import Foundation

/// A session as MCP clients name it: `12` on this device, `12@<host id>` on a paired host.
/// Every device numbers its own sessions, so a host's id is never given bare: a client that dropped the host
/// would type into whichever session has that number here.
struct MCPSessionReference: Hashable {
    var id: UInt64
    /// What names the paired host: its id in what the server gives out, anything `HostSelector` takes in what it is given.
    var host: String?

    var text: String {
        host.map { "\(id)@\($0)" } ?? String(id)
    }
}

extension MCPSessionReference {
    init?(argument: Any?) {
        if let text = argument as? String {
            // A host's name may hold an "@" too; the id is what stands before the first.
            let parts = text.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
            guard let id = UInt64(parts[0]) else { return nil }
            guard parts.count == 2 else {
                self.init(id: id)
                return
            }
            guard !parts[1].isEmpty else { return nil }
            self.init(id: id, host: String(parts[1]))
        } else if let number = argument as? NSNumber, number.int64Value >= 0 {
            self.init(id: number.uint64Value)
        } else {
            return nil
        }
    }
}

struct MCPSessionInfo {
    var reference: MCPSessionReference
    /// The paired host's name; nil on this device.
    var hostName: String?
    var title: String
    var columns: UInt16
    var rows: UInt16
    var isAttached: Bool
    var processName: String?
    var currentDirectory: String?
    var isMCPOwned: Bool
}

struct MCPHostInfo {
    var id: String
    var name: String
    /// Why its sessions are missing from the list; nil when they are in it.
    var failure: String?
}

struct MCPSessionListing {
    var sessions: [MCPSessionInfo]
    var hosts: [MCPHostInfo]
    /// Why `hosts` is empty when it may not be.
    var hostsFailure: String?
}
