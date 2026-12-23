import Dispatch
import Foundation
import Network
import XPC

// What a host makes of a spare connection: the real `RemoteClient`
// (`ighostvtd-remote`'s side of a device's connection) on loopback and an
// ephemeral port, its service `remote-lab-host`'s, and behind it a daemon
// that answers every request with success. A spare is not a device
// connected (`countsAsConnected`, what the host's status and its Live
// Activity report) until it is used.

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
        Thread.sleep(forTimeInterval: 0.005)
    }
    return condition()
}

let daemonQueue = DispatchQueue(label: "remote-spare.daemon")
nonisolated(unsafe) var daemonPeers: [xpc_connection_t] = []
let daemonListener = xpc_connection_create(nil, daemonQueue)
xpc_connection_set_event_handler(daemonListener) { peer in
    guard xpc_get_type(peer) == iGhostVTXPC.typeConnection else { return }
    daemonPeers.append(peer)
    xpc_connection_set_target_queue(peer, daemonQueue)
    xpc_connection_set_event_handler(peer) { message in
        guard xpc_get_type(message) == iGhostVTXPC.typeDictionary,
              let reply = xpc_dictionary_create_reply(message)
        else { return }
        xpc_dictionary_set_uint64(reply, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_int64(reply, iGhostVTWireKey.code, iGhostVTReplyCode.success.rawValue)
        xpc_connection_send_message(peer, reply)
    }
    xpc_connection_activate(peer)
}
xpc_connection_activate(daemonListener)

let device = RemoteStore.Device(id: UUID().uuidString, name: "device", key: Data(repeating: 5, count: 32))
let service = RemoteService(device: device, hostID: UUID().uuidString, daemon: xpc_endpoint_create(daemonListener))
let key = RemoteTLS.Key(identity: Data(device.id.utf8), secret: device.key)
let listener = try! NWListener(using: RemoteTLS.listenerParameters(keys: [key]), on: ListenerPort.free())
listener.newConnectionHandler = { service.accept($0) }
listener.start(queue: service.queue)
precondition(waitUntil(5) { (listener.port?.rawValue ?? 0) != 0 }, "the host listens")

/// A device's end of one connection.
final class Device: @unchecked Sendable {
    private let queue = DispatchQueue(label: "remote-spare.device")
    private let frames: RemoteFrameConnection
    private var answers: [UInt64: xpc_object_t] = [:]
    private var isReady = false
    private var lastTag: UInt64 = 0

    init() {
        let parameters = RemoteTLS.parameters(keys: [key], serverName: service.relayHostID)
        frames = RemoteFrameConnection(
            connection: NWConnection(host: "127.0.0.1", port: listener.port!, using: parameters),
            queue: queue
        )
        frames.onReady = { [weak self] in self?.isReady = true }
        frames.onFrame = { [weak self] header, object in self?.answers[header.tag] = object }
        frames.start()
        precondition(waitUntil(5) { queue.sync { isReady } }, "TLS comes up")
    }

    /// The host's answer, if it is success.
    @discardableResult
    func ask(_ operation: iGhostVTOperation, _ fill: (xpc_object_t) -> Void = { _ in }) -> xpc_object_t? {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.operation, operation.rawValue)
        fill(message)
        let tag = queue.sync {
            lastTag += 1
            frames.send(.request, tag: lastTag, object: message)
            return lastTag
        }
        _ = waitUntil(5) { queue.sync { answers[tag] != nil } }
        guard let answer = queue.sync(execute: { answers[tag] }),
              xpc_dictionary_get_int64(answer, iGhostVTWireKey.code) == iGhostVTReplyCode.success.rawValue
        else { return nil }
        return answer
    }

    /// A hello with the proof, and with `spare` set or left out as 1.7.0
    /// (462) does.
    func hello(asSpare: Bool) -> xpc_object_t? {
        let exporter = queue.sync { RemoteTLS.exporterSecret(of: frames.connection)! }
        return ask(.hello) { hello in
            xpc_dictionary_set_string(hello, iGhostVTWireKey.deviceID, device.id)
            xpc_dictionary_set_string(hello, iGhostVTWireKey.appVersion, RemoteAccess.wireVersion)
            let proof = RemoteDeviceProof.make(key: device.key, exporterSecret: exporter, deviceID: device.id)
            proof.withUnsafeBytes {
                xpc_dictionary_set_data(hello, iGhostVTWireKey.confirmation, $0.baseAddress!, $0.count)
            }
            if asSpare {
                xpc_dictionary_set_bool(hello, iGhostVTWireKey.spare, true)
            }
        }
    }

    func close() {
        queue.sync { frames.close(reason: "done") }
    }
}

func connected() -> Int {
    service.queue.sync { service.connectedCount }
}

func seen() -> Int {
    service.queue.sync { service.seenCount }
}

print("remote-spare: a spare, and what uses it")
for (name, operation) in [
    ("opening a session", .openSession),
    ("attaching", .attachSession),
    ("writing", .write),
] as [(String, iGhostVTOperation)] {
    let spare = Device()
    let before = seen()
    let answer = spare.hello(asSpare: true)
    check(
        answer.map { xpc_dictionary_get_bool($0, iGhostVTWireKey.spare) } == true,
        "its hello is answered, by a host that takes spares"
    )
    check(seen() == before + 1, "and the device noted as seen")
    check(connected() == 0, "it is not a device connected")
    check(spare.ask(.ping) != nil && connected() == 0, "nor once it pings")
    check(seen() == before + 1, "which says nothing of the device being used")
    check(spare.ask(.listSessions) != nil && connected() == 0, "nor once it lists the sessions")
    check(seen() == before + 2, "though the device is noted as seen, as by a list over a connection of its own")
    check(spare.ask(operation) != nil && connected() == 1, "\(name) makes it one")
    check(spare.ask(.listSessions) != nil && connected() == 1 && seen() == before + 2, "for good")
    spare.close()
    check(waitUntil(5) { connected() == 0 }, "until it closes")
}

print("remote-spare: a hello that says nothing of spares, as 1.7.0's (462)")
do {
    let tab = Device()
    check(tab.hello(asSpare: false) != nil && connected() == 1, "is a device connected at once")
    tab.close()
    check(waitUntil(5) { connected() == 0 }, "until it closes")
}

if failures == 0 {
    print("remote-spare: all passed")
} else {
    print("remote-spare: \(failures) failed")
    exit(1)
}
