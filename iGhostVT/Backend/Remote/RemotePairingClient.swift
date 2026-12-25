import Foundation
import Network
@preconcurrency import XPC

/// SPAKE2+ pairing client over the public pairing TLS key; verifies the host's confirmation before replying.
enum RemotePairingClient {
    enum Failure: LocalizedError {
        case unreachable
        case refused(String)
        case wrongCode
        case protocolError
        /// The host runs another iGhostVT; its version, or empty when it
        /// did not say.
        case versionMismatch(String)

        var errorDescription: String? {
            switch self {
            case .unreachable:
                String(localized: "Unable to reach the other device. Check that remote access is on there, and that both devices are on the same network or use the same relay.")
            case let .versionMismatch(theirs):
                RemoteVersionText.mismatch(theirs: theirs, name: nil)
            case let .refused(message):
                message
            case .wrongCode:
                String(localized: "Incorrect code. Try again.")
            case .protocolError:
                String(localized: "Unable to pair. Try again.")
            }
        }
    }

    @MainActor
    static func pair(with host: DiscoveredRemoteHost, code: String) async throws -> PairedRemoteHost {
        let deviceID = RemoteDeviceIdentity.deviceID
        let deviceName = RemoteDeviceIdentity.deviceName
        // A host that advertises no version is older than the rule.
        if !RemoteAccess.isCompatible(host.appVersion ?? "") {
            throw Failure.versionMismatch(host.appVersion ?? "")
        }
        let session = PairingSession(endpoint: host.endpoint, hostID: host.id)
        defer { session.close() }
        let exchange = try PairingExchange(role: .prover, code: code)

        let start = XPCWire.message(.pairStart)
        xpc_dictionary_set_string(start, iGhostVTWireKey.deviceID, deviceID)
        xpc_dictionary_set_string(start, iGhostVTWireKey.deviceName, deviceName)
        xpc_dictionary_set_string(start, iGhostVTWireKey.appVersion, RemoteAccess.wireVersion)
        try XPCWire.setData(exchange.makeShare(), iGhostVTWireKey.share, in: start)
        let answer = try await session.request(start)
        try check(answer)
        guard let hostShare = XPCWire.data(iGhostVTWireKey.share, in: answer),
              let hostConfirmation = XPCWire.data(iGhostVTWireKey.confirmation, in: answer),
              let hostID = XPCWire.string(iGhostVTWireKey.hostID, in: answer),
              let hostName = XPCWire.string(iGhostVTWireKey.hostName, in: answer)
        else { throw Failure.protocolError }
        guard hostID == host.id, hostID != RemoteHostDirectory.storedOwnHostID else { throw Failure.protocolError }

        try exchange.receiveShare(hostShare)
        let deviceKey: Data
        do {
            let sessionKey = try exchange.verifyConfirmation(hostConfirmation)
            deviceKey = PairingExchange.deviceKey(sessionKey: sessionKey, hostID: hostID, deviceID: deviceID)
        } catch {
            throw Failure.wrongCode
        }
        let finish = XPCWire.message(.pairFinish)
        try XPCWire.setData(exchange.makeConfirmation(), iGhostVTWireKey.confirmation, in: finish)
        try await check(session.request(finish))

        let paired = PairedRemoteHost(
            id: hostID,
            name: RemoteAccess.sanitizedName(hostName),
            nickname: PairedRemoteHostStore.host(id: hostID)?.nickname,
            deviceID: deviceID,
            deviceKey: deviceKey,
            pairedAt: Date(),
            // Through the relay the remote endpoint is the relay's, not the host's.
            lastAddress: host.viaRelay
                ? nil
                : PairedRemoteHostStore.rememberedAddress(of: session.connection, hostID: hostID),
            lastSeen: Date(),
        )
        guard PairedRemoteHostStore.save(paired) else { throw Failure.protocolError }
        AppLog.info(.transport, "paired with \(paired.name) (\(hostID))")
        return paired
    }

    private static func check(_ reply: xpc_object_t) throws {
        let code = XPCWire.replyCode(of: reply)
        if code == .unsupportedVersion {
            throw Failure.versionMismatch(XPCWire.string(iGhostVTWireKey.appVersion, in: reply) ?? "")
        }
        guard code == .success else {
            if let message = XPCWire.string(iGhostVTWireKey.errorMessage, in: reply) {
                throw Failure.refused(message)
            }
            throw Failure.protocolError
        }
    }
}

/// One pairing connection: requests in, replies out, in order.
private final class PairingSession: @unchecked Sendable {
    private let queue = DispatchQueue(label: "\(AppEdition.identifierPrefix).pairing")
    private let frames: RemoteFrameConnection
    private var waiting: [UInt64: CheckedContinuation<xpc_object_t, Error>] = [:]
    private var nextTag: UInt64 = 1
    private var isClosed = false

    init(endpoint: NWEndpoint, hostID: String) {
        let parameters = RemoteTLS.parameters(
            keys: [RemoteTLS.Key(identity: RemoteAccess.pairingIdentity, secret: RemoteAccess.pairingKey)],
            serverName: hostID,
        )
        RemoteNetwork.keepOnLocalNetwork(parameters, to: endpoint)
        frames = RemoteFrameConnection(connection: NWConnection(to: endpoint, using: parameters), queue: queue)
        frames.onFrame = { [weak self] header, object in
            guard let self, header.kind == .reply else { return }
            waiting.removeValue(forKey: header.tag)?.resume(returning: object)
        }
        frames.onClosed = { [weak self] _ in
            guard let self else { return }
            isClosed = true
            let pending = waiting
            waiting.removeAll()
            for continuation in pending.values {
                continuation.resume(throwing: RemotePairingClient.Failure.unreachable)
            }
        }
        queue.async { [frames] in
            frames.start()
        }
    }

    func request(_ message: xpc_object_t) async throws -> xpc_object_t {
        let box = XPCBox(message)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard !isClosed else {
                    continuation.resume(throwing: RemotePairingClient.Failure.unreachable)
                    return
                }
                let tag = nextTag
                nextTag &+= 1
                waiting[tag] = continuation
                frames.send(.request, tag: tag, object: box.object)
                queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                    self?.waiting.removeValue(forKey: tag)?.resume(throwing: RemotePairingClient.Failure.unreachable)
                }
            }
        }
    }

    func close() {
        queue.async { [frames] in
            frames.close(reason: "pairing over")
        }
    }

    var connection: NWConnection {
        frames.connection
    }
}
