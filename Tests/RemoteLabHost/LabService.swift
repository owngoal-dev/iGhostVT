import Dispatch
import Foundation
import Network
@preconcurrency import XPC

// What `RemoteClient` asks of `ighostvtd-remote`'s `RemoteService`, for one
// device known in advance: no Bonjour, no relay, no store on disk, pairing
// only with a code given at launch and never kept, and the daemon reached
// through an anonymous XPC endpoint in this process instead of the mach
// service.

enum RemoteStore {
    struct Device {
        var id: String
        var name: String
        var key: Data
    }
}

enum PairingRefusal: Error {
    case notOpen
    case mismatch

    var message: String {
        switch self {
        case .notOpen: "Pairing is not open on this lab host."
        case .mismatch: "The code is incorrect."
        }
    }
}

/// Holds no power assertion: the lab runs while someone is at the Mac.
final class RemoteWakeLock: @unchecked Sendable {
    static let shared = RemoteWakeLock()

    func noteInput() {}
    func noteOutput() {}
}

final class RemoteService: @unchecked Sendable {
    let queue = DispatchQueue(
        label: "remote-lab-host.remote",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem,
    )
    private let labDevice: RemoteStore.Device
    private let hostID: String
    private let daemon: xpc_endpoint_t
    /// `--pair-code`: a pairing window open for the host's life.
    private let pairingCode: String?
    private var clients: [ObjectIdentifier: RemoteClient] = [:]
    private var lingering: [ObjectIdentifier: RemoteClient] = [:]

    init(device: RemoteStore.Device, hostID: String, daemon: xpc_endpoint_t, pairingCode: String?) {
        labDevice = device
        self.hostID = hostID
        self.daemon = daemon
        self.pairingCode = pairingCode
    }

    func accept(_ connection: NWConnection) {
        let client = RemoteClient(
            connection: connection,
            address: RemoteNetwork.addressDescription(connection.endpoint),
            viaRelay: false,
            service: self,
        )
        clients[ObjectIdentifier(client)] = client
        client.start()
    }

    /// On `queue`, as the helper's mach-service connection is.
    func makeDaemonConnection() -> xpc_connection_t? {
        let connection = xpc_connection_create_from_endpoint(daemon)
        xpc_connection_set_target_queue(connection, queue)
        return connection
    }

    func handshakeEnded() {}

    func holder(of sessionID: UInt64, deviceID: String, other client: RemoteClient) -> RemoteClient? {
        (Array(clients.values) + Array(lingering.values)).first {
            $0 !== client && $0.deviceID == deviceID && $0.holds(sessionID)
        }
    }

    func clientLingering(_ client: RemoteClient) {
        clients.removeValue(forKey: ObjectIdentifier(client))
        lingering[ObjectIdentifier(client)] = client
    }

    func lingerEnded(_ client: RemoteClient) {
        lingering.removeValue(forKey: ObjectIdentifier(client))
    }

    func clientClosed(_ client: RemoteClient) {
        clients.removeValue(forKey: ObjectIdentifier(client))
    }

    func device(id: String) -> RemoteStore.Device? {
        id == labDevice.id ? labDevice : nil
    }

    func noteSeen(deviceID _: String, name _: String?) {}

    /// As the helper answers a `pairStart`, with no attempt limit.
    func beginPairing(
        client _: RemoteClient,
        deviceID _: String,
        share: Data,
    ) -> Result<(exchange: PairingExchange, reply: xpc_object_t), PairingRefusal> {
        guard let pairingCode else { return .failure(.notOpen) }
        do {
            let exchange = try PairingExchange(role: .verifier, code: pairingCode)
            try exchange.receiveShare(share)
            let reply = xpc_dictionary_create(nil, nil, 0)
            try RemoteXPC.setData(exchange.makeShare(), for: iGhostVTWireKey.share, in: reply)
            try RemoteXPC.setData(exchange.makeConfirmation(), for: iGhostVTWireKey.confirmation, in: reply)
            xpc_dictionary_set_string(reply, iGhostVTWireKey.hostID, hostID)
            xpc_dictionary_set_string(reply, iGhostVTWireKey.hostName, labDevice.name)
            return .success((exchange, reply))
        } catch {
            return .failure(.mismatch)
        }
    }

    /// Whether the device proved the code; the device is not kept.
    func finishPairing(
        client _: RemoteClient,
        exchange: PairingExchange,
        deviceID: String,
        deviceName: String,
        confirmation: Data,
    ) -> Bool {
        guard (try? exchange.verifyConfirmation(confirmation)) != nil else { return false }
        print("paired \(deviceName) (\(deviceID))")
        return true
    }
}
