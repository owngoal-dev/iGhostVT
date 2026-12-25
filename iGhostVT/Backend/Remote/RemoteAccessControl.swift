import Foundation
@preconcurrency import XPC

/// Local device's remote-access status from `remoteStatus`.
struct RemoteAccessStatus: Equatable, Sendable {
    struct Device: Identifiable, Equatable, Sendable {
        var id: String
        var name: String
        var pairedAt: Date
        var lastSeen: Date?
    }

    struct FailedAttempt: Equatable, Sendable {
        var address: String
        var time: Date
    }

    var isEnabled = false
    var state = RemoteAccessState.off
    var failureMessage: String?
    var hostID: String?
    var hostName: String?
    var connectedCount = 0
    var devices: [Device] = []
    var pairingCode: String?
    var pairingExpiresAt: Date?
    var failedAttempts: [FailedAttempt] = []
    /// Relay fingerprint in use by the helper (empty = none, nil = helper not running).
    var relayFingerprint: String?
    var relayState = RelayState.off

    /// True when the daemon could not be reached.
    var isUnavailable = false
}

/// Local-only remote-access management operations against `ighostvtd`.
enum RemoteAccessControl {
    static func status() async -> RemoteAccessStatus {
        await request(.remoteStatus)
    }

    static func setEnabled(_ enabled: Bool) async -> RemoteAccessStatus {
        await request(.setRemoteAccess) { xpc_dictionary_set_bool($0, iGhostVTWireKey.enabled, enabled) }
    }

    static func beginPairing(throughRelay: Bool = false) async -> RemoteAccessStatus {
        await request(.beginPairing) { xpc_dictionary_set_bool($0, iGhostVTWireKey.relayPairing, throughRelay) }
    }

    /// Sends the relay configuration to the helper, or clears it when `nil`.
    static func setRelay(_ configuration: Data?) async -> RemoteAccessStatus {
        let data = configuration ?? Data()
        return await request(.setRelayConfiguration) { message in
            XPCWire.setData(data, iGhostVTWireKey.relay, in: message)
        }
    }

    static func endPairing() async -> RemoteAccessStatus {
        await request(.endPairing)
    }

    static func setHostName(_ name: String?) async -> RemoteAccessStatus {
        await request(.setHostName) { xpc_dictionary_set_string($0, iGhostVTWireKey.hostName, name ?? "") }
    }

    static func revoke(deviceID: String) async -> RemoteAccessStatus {
        await request(.revokeRemoteDevice) { xpc_dictionary_set_string($0, iGhostVTWireKey.deviceID, deviceID) }
    }

    private static func request(
        _ operation: iGhostVTOperation,
        _ fill: (xpc_object_t) -> Void = { _ in },
    ) async -> RemoteAccessStatus {
        await DaemonEndpoint.local.request(
            operation,
            queueLabel: "\(AppEdition.identifierPrefix).client.remote-access",
            configure: fill,
            decode: parse,
        ) ?? RemoteAccessStatus(isUnavailable: true)
    }

    private static func parse(_ reply: xpc_object_t) -> RemoteAccessStatus {
        guard xpc_get_type(reply) == iGhostVTXPC.typeDictionary,
              xpc_dictionary_get_value(reply, iGhostVTWireKey.remoteState) != nil
        else { return RemoteAccessStatus(isUnavailable: true) }
        var status = RemoteAccessStatus()
        status.isEnabled = xpc_dictionary_get_bool(reply, iGhostVTWireKey.enabled)
        status.state = XPCWire.string(iGhostVTWireKey.remoteState, in: reply)
            .flatMap(RemoteAccessState.init(rawValue:)) ?? .off
        status.failureMessage = XPCWire.string(iGhostVTWireKey.errorMessage, in: reply)
        status.hostID = XPCWire.string(iGhostVTWireKey.hostID, in: reply)
        status.hostName = XPCWire.string(iGhostVTWireKey.hostName, in: reply)
        status.connectedCount = Int(xpc_dictionary_get_uint64(reply, iGhostVTWireKey.connectedCount))
        status.pairingCode = XPCWire.string(iGhostVTWireKey.pairingCode, in: reply)
        status.relayFingerprint = XPCWire.string(iGhostVTWireKey.relayFingerprint, in: reply)
        status.relayState = XPCWire.string(iGhostVTWireKey.relayState, in: reply)
            .flatMap(RelayState.init(rawValue:)) ?? .off
        status.pairingExpiresAt = date(iGhostVTWireKey.pairingExpiresAt, in: reply)
        status.devices = entries(iGhostVTWireKey.devices, in: reply).compactMap { entry in
            guard let id = XPCWire.string(iGhostVTWireKey.deviceID, in: entry) else { return nil }
            return RemoteAccessStatus.Device(
                id: id,
                name: XPCWire.string(iGhostVTWireKey.deviceName, in: entry) ?? id,
                pairedAt: date(iGhostVTWireKey.time, in: entry) ?? Date(),
                lastSeen: date(iGhostVTWireKey.lastSeen, in: entry),
            )
        }
        status.failedAttempts = entries(iGhostVTWireKey.pairingFailures, in: reply).compactMap { entry in
            guard let address = XPCWire.string(iGhostVTWireKey.address, in: entry),
                  let time = date(iGhostVTWireKey.time, in: entry)
            else { return nil }
            return RemoteAccessStatus.FailedAttempt(address: address, time: time)
        }
        return status
    }

    private static func date(_ key: String, in dictionary: xpc_object_t) -> Date? {
        guard xpc_dictionary_get_value(dictionary, key) != nil else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(xpc_dictionary_get_int64(dictionary, key)))
    }

    private static func entries(_ key: String, in dictionary: xpc_object_t) -> [xpc_object_t] {
        guard let array = xpc_dictionary_get_value(dictionary, key),
              xpc_get_type(array) == iGhostVTXPC.typeArray
        else { return [] }
        return (0 ..< xpc_array_get_count(array)).map { xpc_array_get_value(array, $0) }
            .filter { xpc_get_type($0) == iGhostVTXPC.typeDictionary }
    }
}
