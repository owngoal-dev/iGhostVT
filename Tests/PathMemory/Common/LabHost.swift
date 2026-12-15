import CryptoKit
import Foundation
import Network
import XPC

// What both path-memory checks share: a TLS-PSK host on loopback and an
// ephemeral port — never RemoteAccess.port, and never the user's own
// daemon — and a paired host whose last address answers nothing.

nonisolated(unsafe) var failures = 0

func check(_ condition: Bool, _ description: String) {
    if condition {
        print("  ok   \(description)")
    } else {
        failures += 1
        print("  FAIL \(description)")
    }
}

func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return true
        }
        Thread.sleep(forTimeInterval: 0.002)
    }
    return condition()
}

func milliseconds(_ seconds: TimeInterval) -> String {
    String(format: "%.0f ms", seconds * 1000)
}

let deviceKey = Data(SHA256.hash(data: Data("path-memory device".utf8)))
let deviceID = "DEVICE-1"
let hostID = "HOST-1"

/// A last address that answers nothing: 127.0.0.2 is not this Mac's, and
/// loopback drops what is sent to it unanswered, as the LAN address of a
/// host the device has left behind does on a network that routes it
/// nowhere.
let unansweredAddress = "127.0.0.2"

func pairedHost(lastAddress: String? = unansweredAddress) -> PairedRemoteHost {
    PairedRemoteHost(
        id: hostID,
        name: "loopback",
        deviceID: deviceID,
        deviceKey: deviceKey,
        pairedAt: Date(),
        lastAddress: lastAddress,
    )
}

/// A host that answers every request with success, as one answers hello.
/// The relay is one of these too: TLS-PSK runs through a relay end to end.
final class LabHost: @unchecked Sendable {
    private let queue = DispatchQueue(label: "path-memory.host")
    private let listener: NWListener
    /// Confined to `queue`.
    private var connections: [RemoteFrameConnection] = []
    private var accepted: [Date] = []
    private var isListening = false
    private(set) var endpoint: NWEndpoint!

    init() {
        let keys = [RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey)]
        listener = try! NWListener(using: RemoteTLS.parameters(keys: keys), on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.isListening = true
            }
        }
        listener.start(queue: queue)
        precondition(waitUntil(5) { queue.sync { isListening } }, "the lab host listens")
        endpoint = .hostPort(host: "127.0.0.1", port: listener.port!)
    }

    private func accept(_ connection: NWConnection) {
        accepted.append(Date())
        let frames = RemoteFrameConnection(connection: connection, queue: queue)
        connections.append(frames)
        frames.onFrame = { [weak frames] header, _ in
            guard let frames, header.tag != 0 else { return }
            let reply = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.version, iGhostVTProtocol.version)
            xpc_dictionary_set_int64(reply, iGhostVTWireKey.code, iGhostVTReplyCode.success.rawValue)
            frames.send(.reply, tag: header.tag, object: reply)
        }
        frames.start()
    }

    /// When each connection came in, in order.
    var acceptedAt: [Date] {
        queue.sync { accepted }
    }

    func stop() {
        queue.sync {
            for frames in connections {
                frames.close(reason: "done")
            }
            listener.cancel()
        }
    }
}

/// A relay configuration that reaches `endpoint`.
func relayConfiguration(to endpoint: NWEndpoint) -> RelayConfiguration {
    guard case let .hostPort(_, port) = endpoint else { fatalError("a host and port") }
    let object: [String: Any] = [
        "format": RelayConfiguration.format,
        "version": RelayConfiguration.formatVersion,
        "endpoint": "127.0.0.1:\(port.rawValue)",
        "relayID": "pathmemory",
        "key": P256.Signing.PrivateKey().rawRepresentation.base64EncodedString(),
    ]
    let data = try! JSONSerialization.data(withJSONObject: object)
    return try! RelayConfiguration(data: data)
}

/// A directory of the check's own, removed as it ends.
func scratchDirectory(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(getpid())", isDirectory: true)
    try? FileManager.default.removeItem(at: url)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
