import CryptoKit
import Foundation
import Network

/// Parsed `.vtrpsc` relay configuration (`Relay/PROTOCOL.md`).
/// `key` is a member private key — never log it or send it to the relay.
struct RelayConfiguration: Equatable, Sendable {
    static let format = "ighostvt-relay"
    /// File schema version (distinct from `RelayControl.protocolVersion`).
    static let formatVersion = 1
    static let fileExtension = "vtrpsc"
    static let defaultPort: UInt16 = 46405
    #if !GHOST_REMOTE
        /// Shared Application Support subpath read by the Mac app and written by `ighostvt-cli remote relay`.
        static let macStoreSubpath = "iGhostVT/Relay.vtrpsc"
        /// Darwin notification posted when another process rewrites `Relay.vtrpsc`.
        static let storeChangedNotification = "wiki.qaq.ighostvt.relay-configuration"
    #endif

    enum ParseError: LocalizedError {
        case notConfiguration
        case unsupportedVersion
        case invalid

        var errorDescription: String? {
            switch self {
            case .notConfiguration:
                String(localized: "This file is not an iGhostVT relay configuration.")
            case .unsupportedVersion:
                String(localized: "This relay configuration needs a newer version of iGhostVT.")
            case .invalid:
                String(localized: "This relay configuration is damaged.")
            }
        }
    }

    var name: String
    /// A name or an address, an IPv6 one without brackets.
    var host: String
    var port: UInt16
    var relayID: String
    /// The raw 32-byte P-256 scalar.
    var key: Data

    init(data: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["format"] as? String == Self.format
        else { throw ParseError.notConfiguration }
        guard (object["version"] as? Int) == Self.formatVersion else { throw ParseError.unsupportedVersion }
        guard let endpoint = object["endpoint"] as? String,
              let (host, port) = Self.split(endpoint: endpoint),
              let relayID = object["relayID"] as? String, RemoteAccess.isValidIdentifier(relayID),
              let encodedKey = object["key"] as? String,
              let key = Data(base64Encoded: encodedKey),
              (try? P256.Signing.PrivateKey(rawRepresentation: key)) != nil
        else { throw ParseError.invalid }
        let name = (object["name"] as? String).map(RemoteAccess.sanitizedName) ?? relayID
        self.name = name
        self.host = host
        self.port = port
        self.relayID = relayID
        self.key = key
    }

    /// The file's content, as the server writes it.
    func encoded() -> Data {
        let object: [String: Any] = [
            "format": Self.format,
            "version": Self.formatVersion,
            "name": name,
            "endpoint": endpointDescription,
            "relayID": relayID,
            "key": key.base64EncodedString(),
        ]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    /// `host:port`, an IPv6 address bracketed.
    var endpointDescription: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    var endpoint: NWEndpoint {
        .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
    }

    var signingKey: P256.Signing.PrivateKey {
        // Checked when the file was read.
        try! P256.Signing.PrivateKey(rawRepresentation: key)
    }

    /// Non-secret identifier (`relayID/pubKeyPrefix@endpoint`) compared between app and helper.
    var fingerprint: String {
        let digest = SHA256.hash(data: signingKey.publicKey.derRepresentation)
        let prefix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(relayID)/\(prefix)@\(endpointDescription)"
    }

    private static func split(endpoint: String) -> (String, UInt16)? {
        let host: Substring
        let portText: Substring?
        if endpoint.hasPrefix("[") {
            guard let close = endpoint.firstIndex(of: "]") else { return nil }
            host = endpoint[endpoint.index(after: endpoint.startIndex) ..< close]
            let rest = endpoint[endpoint.index(after: close)...]
            if rest.isEmpty {
                portText = nil
            } else {
                guard rest.hasPrefix(":") else { return nil }
                portText = rest.dropFirst()
            }
        } else {
            let parts = endpoint.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return nil }
            host = parts[0]
            portText = parts.count == 2 ? parts[1] : nil
        }
        guard !host.isEmpty, host.utf8.count <= 253,
              host.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "/" })
        else { return nil }
        guard let portText else { return (String(host), defaultPort) }
        guard let port = UInt16(portText), port != 0 else { return nil }
        return (String(host), port)
    }
}
