import Dispatch
import Foundation
import Network
@preconcurrency import XPC

// What `RemoteClient` asks of `ighostvtd-remote`'s `RemoteService`, for one
// device known in advance: no Bonjour, no relay, no pairing, no store on
// disk, and the daemon reached through an anonymous XPC endpoint in this
// process instead of the mach service.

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
    private let daemon: xpc_endpoint_t
    private var clients: [ObjectIdentifier: RemoteClient] = [:]
    private var lingering: [ObjectIdentifier: RemoteClient] = [:]

    init(device: RemoteStore.Device, daemon: xpc_endpoint_t) {
        labDevice = device
        self.daemon = daemon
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

    func beginPairing(
        client _: RemoteClient,
        deviceID _: String,
        share _: Data,
    ) -> Result<(exchange: PairingExchange, reply: xpc_object_t), PairingRefusal> {
        .failure(.notOpen)
    }

    func finishPairing(
        client _: RemoteClient,
        exchange _: PairingExchange,
        deviceID _: String,
        deviceName _: String,
        confirmation _: Data,
    ) -> Bool {
        false
    }
}
