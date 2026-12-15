import CryptoKit
import Foundation
import Network
import XPC

// What both path-memory checks share: TLS-PSK hosts on loopback, and a
// paired host whose last address answers nothing. A last address is dialled
// at RemoteAccess.port, which the Makefile builds these checks with a free
// port of their own for: never the user's daemon's.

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

/// What the race checks need of this Mac, or why they cannot run here.
func raceCannotRun() -> String? {
    if RemoteAccess.port == 46404 {
        return "built with the remote-access port, which this Mac's own daemon may hold; build through the Makefile"
    }
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let head else { return nil }
    defer { freeifaddrs(head) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = head
    while let entry = cursor?.pointee {
        defer { cursor = entry.ifa_next }
        guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
        let bytes = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            withUnsafeBytes(of: $0.pointee.sin_addr) { [UInt8]($0) }
        }
        if bytes == [127, 0, 0, 2] {
            return "\(unansweredAddress) is this Mac's own address here"
        }
    }
    return nil
}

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
    private var handshakeDelay: TimeInterval = 0
    private var answerDelay: TimeInterval = 0
    private var closeDelay: TimeInterval?
    private var unusedLimit: TimeInterval?
    private var requestCount = 0
    private(set) var endpoint: NWEndpoint!

    /// `port`: where a last address is dialled (`RemoteAccess.port`), or
    /// any free one.
    init(port: NWEndpoint.Port = .any) {
        let keys = [RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey)]
        let parameters = RemoteTLS.parameters(keys: keys)
        parameters.allowLocalEndpointReuse = true
        listener = try! NWListener(using: parameters, on: port)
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

    /// The handshake of each connection from now on starts this late: a
    /// path that answers, slowly.
    func answerHandshakes(after delay: TimeInterval) {
        queue.sync { handshakeDelay = delay }
    }

    /// Each request from now on is answered this late.
    func answerRequests(after delay: TimeInterval) {
        queue.sync { answerDelay = delay }
    }

    /// From now on a request closes the connection it came on, this much
    /// later and unanswered.
    func closeUnanswered(after delay: TimeInterval = 0) {
        queue.sync { closeDelay = delay }
    }

    /// From now on a connection through TLS that asks nothing is closed
    /// after this long, as a host does after ten seconds.
    func closeUnused(after limit: TimeInterval?) {
        queue.sync { unusedLimit = limit }
    }

    /// Requests that came in, over every connection.
    var requests: Int {
        queue.sync { requestCount }
    }

    private func accept(_ connection: NWConnection) {
        accepted.append(Date())
        let frames = RemoteFrameConnection(connection: connection, queue: queue)
        connections.append(frames)
        var isUsed = false
        frames.onReady = { [weak self, weak frames] in
            guard let self, let unusedLimit else { return }
            queue.asyncAfter(deadline: .now() + unusedLimit) {
                if !isUsed {
                    frames?.close(reason: "asked nothing")
                }
            }
        }
        frames.onFrame = { [weak self, weak frames] header, _ in
            guard let self, let frames, header.tag != 0 else { return }
            isUsed = true
            requestCount += 1
            if let closeDelay {
                queue.asyncAfter(deadline: .now() + closeDelay) { frames.close(reason: "not answering") }
                return
            }
            let reply = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.version, iGhostVTProtocol.version)
            xpc_dictionary_set_int64(reply, iGhostVTWireKey.code, iGhostVTReplyCode.success.rawValue)
            guard answerDelay > 0 else {
                frames.send(.reply, tag: header.tag, object: reply)
                return
            }
            queue.asyncAfter(deadline: .now() + answerDelay) {
                frames.send(.reply, tag: header.tag, object: reply)
            }
        }
        if handshakeDelay > 0 {
            queue.asyncAfter(deadline: .now() + handshakeDelay) { frames.start() }
        } else {
            frames.start()
        }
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
