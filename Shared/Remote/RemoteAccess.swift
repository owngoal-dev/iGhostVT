import CryptoKit
import Foundation
import XPC

/// Remote-access constants shared by the app, CLI, and `ighostvtd-remote`.
/// Uses TLS 1.2 PSK (`RemoteTLS`) carrying `IOWire` frames (`peer` = 0):
/// paired devices prove identity with `RemoteDeviceProof` over the TLS exporter secret;
/// pairing uses the public `pairingKey` with SPAKE2+ (`PairingExchange`) inside.
enum RemoteAccess {
    static let port: UInt16 = 46404
    /// Bonjour service type listed in `NSBonjourServices`.
    static let serviceType = "_ighostvt._tcp"

    enum TXTKey {
        static let hostID = "id"
        static let hostName = "name"
        static let version = "v"
        static let address = "ip"
        static let appVersion = "av"
    }

    static let protocolVersion = "1"

    /// Local marketing version from `Bundle.main` or the sibling `Applications/iGhostVT.app/Info.plist`
    /// (for iOS helpers in `<bootstrap>/usr/libexec`); `unknownVersion` skips compatibility checks in harnesses.
    static let appVersion: String = shortVersion(Bundle.main.infoDictionary)
        ?? shortVersion(siblingAppInfoDictionary())
        ?? unknownVersion

    static let unknownVersion = "0"

    /// Release line advertised on the wire (`x.y.0`) so patches on the same minor line remain compatible.
    static let wireVersion = wireSpelling(of: appVersion)

    static func wireSpelling(of version: String) -> String {
        guard let (major, minor) = releaseLine(of: version) else { return version }
        return "\(major).\(minor).0"
    }

    /// Compatible when major.minor match or either side reports `unknownVersion`.
    static func isCompatible(_ theirs: String?, with ours: String = appVersion) -> Bool {
        guard ours != unknownVersion else { return true }
        guard let theirs else { return false }
        if theirs == ours || theirs == unknownVersion {
            return true
        }
        guard let theirLine = releaseLine(of: theirs), let ourLine = releaseLine(of: ours) else { return false }
        return theirLine == ourLine
    }

    static func lineDescription(_ version: String) -> String {
        guard let (major, minor) = releaseLine(of: version) else { return version }
        return "\(major).\(minor)"
    }

    /// Reads `<bootstrap>/Applications/iGhostVT.app/Info.plist` relative to a standalone helper binary.
    static func siblingAppInfoDictionary() -> [String: Any]? {
        let executable = URL(fileURLWithPath: CommandLine.arguments.first ?? "").resolvingSymlinksInPath()
        let plist = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Applications/iGhostVT.app/Info.plist")
        guard let data = try? Data(contentsOf: plist) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func releaseLine(of version: String) -> (Int, Int)? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { return nil }
        return (major, minor)
    }

    private static func shortVersion(_ info: [String: Any]?) -> String? {
        (info?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Public PSK for pairing handshakes; security comes from SPAKE2+ inside TLS.
    static let pairingIdentity = Data("ighostvt-pairing".utf8)
    static let pairingKey = Data(SHA256.hash(data: Data("wiki.qaq.ighostvt remote pairing v1".utf8)))

    static let pairingCodeLength = 6
    static let pairingWindowSeconds: TimeInterval = 120
    /// Attempts per pairing window; each `pairStart` consumes one regardless of completion.
    static let pairingAttemptLimit = 3

    static let handshakeTimeoutSeconds: TimeInterval = 10
    /// Handshakes at once per path (`ighostvtd-remote` only): each holds its slot for about
    /// two round trips, so this is how many restored tabs connect together.
    static let maximumUnauthenticatedConnections = 16
    /// Queued handshakes tolerated per path when restoring many tabs simultaneously.
    static let maximumWaitingConnections = 32
    /// Tight frame cap before device proof to prevent unauthenticated decode amplification.
    static let maximumUnauthenticatedPayloadByteCount = 16 * 1024
    /// Grace window a dropped device's daemon peer lingers so brief disconnects resume seamlessly.
    static let reconnectGraceSeconds: TimeInterval = 30
    /// End-to-end ping cadence and timeout to detect silent NAT/relay drops on idle links.
    static let linkPingInterval: TimeInterval = 5
    static let linkReplyLimit: TimeInterval = 20
    /// Unacknowledged output window per link so slow relays do not buffer megabytes ahead of control input:
    /// a 1.6 device's, acknowledging every `linkReceiptByteCount`, and the least a 1.7 device's is (`RemoteOutputWindow`).
    static let linkWindowByteCount: UInt64 = 1 << 20
    static let linkReceiptByteCount: UInt64 = 256 * 1024
    static let pathChangeReplyLimit: TimeInterval = 5
    static let deviceSilenceLimit: TimeInterval = 30
    static let maximumDeviceCount = 32
    static let maximumNameByteCount = 64

    static let exporterLabel = "EXPORTER-ighostvt-device-proof"
    static let exporterByteCount = 32

    static var stateDirectory: String {
        #if os(macOS) || targetEnvironment(macCatalyst)
            let home = getenv("HOME").map { String(cString: $0) } ?? "/tmp"
            return home + "/Library/Application Support/iGhostVT/Remote"
        #else
            return "/var/mobile/Library/iGhostVT/Remote"
        #endif
    }

    static func makePairingCode() -> String {
        var generator = SystemRandomNumberGenerator()
        let value = UInt32.random(in: 0 ..< 1_000_000, using: &generator)
        let digits = String(value)
        return String(repeating: "0", count: pairingCodeLength - digits.count) + digits
    }

    static func sanitizedName(_ name: String) -> String {
        var trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { !$0.isNewline && $0 != "\0" }
        while trimmed.utf8.count > maximumNameByteCount {
            trimmed.removeLast()
        }
        return trimmed.isEmpty ? "Unnamed" : trimmed
    }

    static func isValidIdentifier(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 64 && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "-"
        }
    }
}

/// Shared Foundation-backed XPC dictionary helpers (excluded from `ighostvtd` to preserve its no-Foundation boundary).
enum RemoteXPC {
    static func setData(_ data: Data, for key: String, in dictionary: xpc_object_t) {
        data.withUnsafeBytes { buffer in
            // Pass a non-null sentinel pointer when empty so `xpc_dictionary_set_data` records a 0-byte value.
            xpc_dictionary_set_data(dictionary, key, buffer.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!, buffer.count)
        }
    }

    static func data(_ key: String, in dictionary: xpc_object_t) -> Data? {
        withExtendedLifetime(dictionary) {
            var count = 0
            guard let bytes = xpc_dictionary_get_data(dictionary, key, &count) else { return nil }
            return Data(bytes: bytes, count: count)
        }
    }

    static func string(_ key: String, in dictionary: xpc_object_t) -> String? {
        xpc_dictionary_get_string(dictionary, key).map { String(cString: $0) }
    }

    static func date(_ key: String, in dictionary: xpc_object_t) -> Date? {
        guard xpc_dictionary_get_value(dictionary, key) != nil else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(xpc_dictionary_get_int64(dictionary, key)))
    }

    static func dictionaries(_ key: String, in dictionary: xpc_object_t) -> [xpc_object_t] {
        guard let array = xpc_dictionary_get_value(dictionary, key),
              xpc_get_type(array) == iGhostVTXPC.typeArray
        else { return [] }
        return (0 ..< xpc_array_get_count(array)).map { xpc_array_get_value(array, $0) }
            .filter { xpc_get_type($0) == iGhostVTXPC.typeDictionary }
    }
}

/// Session-bound HMAC under a device's key proving identity over the current TLS exporter secret.
enum RemoteDeviceProof {
    static func make(key: Data, exporterSecret: Data, deviceID: String) -> Data {
        var message = exporterSecret
        message.append(Data(deviceID.utf8))
        let code = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key))
        return Data(code)
    }

    static func verify(_ proof: Data, key: Data, exporterSecret: Data, deviceID: String) -> Bool {
        var message = exporterSecret
        message.append(Data(deviceID.utf8))
        return HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: message, using: SymmetricKey(data: key))
    }
}
