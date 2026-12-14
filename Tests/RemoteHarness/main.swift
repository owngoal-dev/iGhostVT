import CryptoKit
import Dispatch
import Foundation
import Network
import XPC

// The remote-access building blocks, on loopback and an ephemeral port —
// never RemoteAccess.port, and never the user's own daemon: the system's
// SPAKE2+ with the right and a wrong code, the device key both ends derive,
// a real TLS 1.2 ECDHE-PSK handshake through Network.framework, the
// exporter secret both ends read, the device proof, and frames both ways.

var failures = 0

func check(_ condition: Bool, _ description: String) {
    if condition {
        print("  ok   \(description)")
    } else {
        failures += 1
        print("  FAIL \(description)")
    }
}

func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return true
        }
        Thread.sleep(forTimeInterval: 0.02)
    }
    return condition()
}

print("pairing exchange")
func pair(proverCode: String, verifierCode: String) -> (prover: SymmetricKey?, verifier: SymmetricKey?) {
    do {
        let prover = try PairingExchange(role: .prover, code: proverCode)
        let verifier = try PairingExchange(role: .verifier, code: verifierCode)
        let x = try prover.makeShare()
        try verifier.receiveShare(x)
        let y = try verifier.makeShare()
        let verifierConfirmation = try verifier.makeConfirmation()
        try prover.receiveShare(y)
        let proverKey = try? prover.verifyConfirmation(verifierConfirmation)
        guard let proverKey else { return (nil, nil) }
        let proverConfirmation = try prover.makeConfirmation()
        let verifierKey = try? verifier.verifyConfirmation(proverConfirmation)
        return (proverKey, verifierKey)
    } catch {
        print("  exchange threw \(error)")
        return (nil, nil)
    }
}

let matched = pair(proverCode: "482913", verifierCode: "482913")
check(matched.prover != nil && matched.verifier != nil, "the same code pairs")
check(matched.prover == matched.verifier, "and both ends hold the same session key")
let mismatched = pair(proverCode: "482914", verifierCode: "482913")
check(mismatched.prover == nil, "a wrong code fails at the prover's check of the host's confirmation")
if let key = matched.prover {
    let a = PairingExchange.deviceKey(sessionKey: key, hostID: "H", deviceID: "D")
    let b = PairingExchange.deviceKey(sessionKey: key, hostID: "H", deviceID: "E")
    check(a.count == 32 && a != b, "the device key is 32 bytes and bound to the device id")
}

let codes = (0 ..< 200).map { _ in RemoteAccess.makePairingCode() }
check(codes.allSatisfy { $0.count == 6 && $0.allSatisfy(\.isNumber) }, "pairing codes are six digits")

print("tls and frames")
let queue = DispatchQueue(label: "remote-harness")
let deviceKey = Data(SHA256.hash(data: Data("device".utf8)))
let deviceID = "DEVICE-1"
let serverKeys = [
    RemoteTLS.Key(identity: RemoteAccess.pairingIdentity, secret: RemoteAccess.pairingKey),
    RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey),
]
let listener = try! NWListener(using: RemoteTLS.parameters(keys: serverKeys), on: .any)
var serverSide: RemoteFrameConnection?
var serverExporter: Data?
var serverReceived: [xpc_object_t] = []
var negotiatedSuite: UInt16 = 0
listener.newConnectionHandler = { connection in
    let frames = RemoteFrameConnection(connection: connection, queue: queue)
    frames.onReady = {
        serverExporter = RemoteTLS.exporterSecret(of: connection)
        if let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata {
            negotiatedSuite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata.securityProtocolMetadata).rawValue
        }
    }
    frames.onFrame = { header, object in
        serverReceived.append(object)
        let reply = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(reply, "echo", "pong")
        frames.send(.reply, tag: header.tag, object: reply)
    }
    serverSide = frames
    frames.start()
}

var listenerReady = false
listener.stateUpdateHandler = { state in
    if case .ready = state {
        listenerReady = true
    }
}

listener.start(queue: queue)
check(waitUntil { queue.sync { listenerReady } }, "a loopback listener comes up")
let port = listener.port!

func connect(_ key: RemoteTLS.Key) -> (RemoteFrameConnection, () -> Bool, () -> [xpc_object_t], () -> String?) {
    let connection = NWConnection(host: "127.0.0.1", port: port, using: RemoteTLS.parameters(keys: [key]))
    let frames = RemoteFrameConnection(connection: connection, queue: queue)
    var ready = false
    var replies: [xpc_object_t] = []
    var closed: String?
    frames.onReady = { ready = true }
    frames.onFrame = { _, object in replies.append(object) }
    frames.onClosed = { closed = $0 }
    frames.start()
    return (frames, { queue.sync { ready } }, { queue.sync { replies } }, { queue.sync { closed } })
}

let device = connect(RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey))
check(waitUntil { device.1() }, "a device key completes the TLS handshake")
check(queue.sync { negotiatedSuite } == RemoteTLS.cipherSuite, "with ECDHE-PSK-CHACHA20-POLY1305 (0x\(String(queue.sync { negotiatedSuite }, radix: 16)))")
let clientExporter = queue.sync { RemoteTLS.exporterSecret(of: device.0.connection) }
check(clientExporter != nil && clientExporter == queue.sync { serverExporter }, "both ends read the same exporter secret")
if let clientExporter {
    let proof = RemoteDeviceProof.make(key: deviceKey, exporterSecret: clientExporter, deviceID: deviceID)
    check(
        RemoteDeviceProof.verify(proof, key: deviceKey, exporterSecret: clientExporter, deviceID: deviceID),
        "the device proof verifies",
    )
    check(
        !RemoteDeviceProof.verify(proof, key: deviceKey, exporterSecret: clientExporter, deviceID: "OTHER"),
        "and not for another device id",
    )
    check(
        !RemoteDeviceProof.verify(proof, key: deviceKey, exporterSecret: Data(count: 32), deviceID: deviceID),
        "nor for another session",
    )
}

let big = xpc_dictionary_create(nil, nil, 0)
let payload = [UInt8](repeating: 0x41, count: 600_000)
xpc_dictionary_set_data(big, "data", payload, payload.count)
queue.sync { _ = device.0.send(.request, tag: 7, object: big) }
check(waitUntil { device.2().count == 1 }, "a 600 KB frame goes over and its reply comes back")
check(queue.sync { serverReceived.count == 1 && xpc_dictionary_get_count(serverReceived[0]) == 1 }, "the frame arrives whole")

// The link window's arithmetic: both ends count the same frame stream, and
// a receipt reports exactly what arrived — once per receipt interval.
if let server = queue.sync(execute: { serverSide }) {
    let flood = xpc_dictionary_create(nil, nil, 0)
    let floodBytes = [UInt8](repeating: 0x42, count: 600_000)
    xpc_dictionary_set_data(flood, "data", floodBytes, floodBytes.count)
    queue.sync { _ = server.send(.event, tag: 0, object: flood) }
    let sent = queue.sync { server.sentByteCount }
    check(
        waitUntil { queue.sync { device.0.receivedByteCount == sent } },
        "what the host sent (\(sent) B) is what the device counts received",
    )
    let framesBefore = queue.sync { serverReceived.count }
    queue.sync { device.0.acknowledgeReceived() }
    check(waitUntil { queue.sync { serverReceived.count == framesBefore + 1 } }, "past the receipt interval the device sends a receipt")
    let receipt = queue.sync { serverReceived.last! }
    check(
        xpc_dictionary_get_uint64(receipt, iGhostVTWireKey.operation) == iGhostVTOperation.ping.rawValue
            && xpc_dictionary_get_uint64(receipt, iGhostVTWireKey.received) == sent,
        "a ping naming every byte received",
    )
    check(
        waitUntil { queue.sync { server.receivedByteCount == device.0.sentByteCount } },
        "and the counts agree the other way too",
    )
    queue.sync { device.0.acknowledgeReceived() }
    Thread.sleep(forTimeInterval: 0.3)
    check(queue.sync { serverReceived.count } == framesBefore + 1, "with nothing new arrived, no second receipt")

    // 1.7 acknowledges every 64 KiB, or 50 ms on once 4 KiB arrived, and
    // says so; 1.6 did every 256 KiB, which a window sized to a slow path
    // would outrun. What a 1.6 host reads, `received`, is as it was.
    /// The receipt a frame of `byteCount` bytes and `wait` seconds bring,
    /// if any, and whether it names every byte received and the spacing.
    func acknowledgement(after byteCount: Int, waiting wait: TimeInterval) -> Bool? {
        let event = xpc_dictionary_create(nil, nil, 0)
        let bytes = [UInt8](repeating: 0x43, count: byteCount)
        xpc_dictionary_set_data(event, "data", bytes, bytes.count)
        queue.sync { _ = server.send(.event, tag: 0, object: event) }
        let sent = queue.sync { server.sentByteCount }
        guard waitUntil(5, { queue.sync { device.0.receivedByteCount == sent } }) else { return nil }
        Thread.sleep(forTimeInterval: wait)
        let before = queue.sync { serverReceived.count }
        queue.sync { device.0.acknowledgeReceived() }
        guard waitUntil(0.5, { queue.sync { serverReceived.count > before } }) else { return nil }
        let receipt = queue.sync { serverReceived.last! }
        return xpc_dictionary_get_uint64(receipt, iGhostVTWireKey.operation) == iGhostVTOperation.ping.rawValue
            && xpc_dictionary_get_uint64(receipt, iGhostVTWireKey.received) == sent
            && xpc_dictionary_get_uint64(receipt, iGhostVTWireKey.receiptByteCount) == RemoteOutputWindow.receiptByteCount
            && xpc_dictionary_get_count(receipt) == 4
    }
    check(acknowledgement(after: 70000, waiting: 0) == true, "70 KB on, a receipt naming every byte and the 64 KiB spacing")
    check(acknowledgement(after: 10000, waiting: 0.06) == true, "10 KB and 50 ms on, another")
    check(acknowledgement(after: 2000, waiting: 0.06) == nil, "never for less than 4 KiB, however long since")
}

// Frame compression: host to device only, and only to a device that took it.
print("frame compression")
if let server = queue.sync(execute: { serverSide }) {
    let text = Array(String(repeating: "drwxr-xr-x  12 mobile  staff  384 Oct 11 02:19 Library\r\n", count: 8000).utf8)
    let output = xpc_dictionary_create(nil, nil, 0)
    xpc_dictionary_set_data(output, "data", text, text.count)
    let before = (queue.sync { device.0.receivedWireByteCount }, device.2().count)
    queue.sync {
        device.0.acceptsCompressedInput = true
        server.compressesOutput = true
        _ = server.send(.event, tag: 0, object: output)
    }
    check(waitUntil { device.2().count == before.1 + 1 }, "a compressed frame arrives")
    let arrived = device.2().last!
    var count = 0
    let bytes = xpc_dictionary_get_data(arrived, "data", &count)
    check(count == text.count && bytes.map { Array(UnsafeRawBufferPointer(start: $0, count: count)) == text } == true, "and unpacks to exactly what was sent")
    let wire = queue.sync { device.0.receivedWireByteCount } - before.0
    check(wire < UInt64(text.count / 4), "in a fraction of the bytes (\(wire) B for \(text.count) B)")
    check(
        waitUntil { queue.sync { device.0.receivedByteCount == server.sentByteCount } },
        "and both ends count it for the link window as the plain frame it stands for",
    )
    check(
        queue.sync { device.0.receivedByteCount } - queue.sync { device.0.receivedWireByteCount } > UInt64(text.count / 2),
        "so the window bounds terminal output, not wire bytes",
    )
    var plainFrame: [UInt8] = []
    check(RemoteFrameCompression.frame(kind: .event, tag: 0, payload: [UInt8](repeating: 7, count: 0)) == nil, "an empty payload is not compressed")
    let random = (0 ..< 64 * 1024).map { _ in UInt8.random(in: 0 ... 255) }
    check(RemoteFrameCompression.frame(kind: .event, tag: 0, payload: random) == nil, "nor one that does not shrink")
    if let frame = RemoteFrameCompression.frame(kind: .event, tag: 9, payload: text) {
        plainFrame = frame
        let body = frame.withUnsafeBytes { UnsafeRawBufferPointer(rebasing: $0[IOWire.headerByteCount...]) }
        check(RemoteFrameCompression.decompress(body, limit: text.count) == text, "a body unpacks within its own length")
        check(RemoteFrameCompression.decompress(body, limit: text.count - 1) == nil, "and one claiming more than the limit is refused before decoding")
        var lying = Array(frame[IOWire.headerByteCount...])
        lying.withUnsafeMutableBytes { $0.storeBytes(of: UInt32(text.count - 1).littleEndian, toByteOffset: 0, as: UInt32.self) }
        check(lying.withUnsafeBytes { RemoteFrameCompression.decompress($0, limit: text.count) } == nil, "as is one that unpacks to more than it says")
        let cut = Array(frame[IOWire.headerByteCount ..< frame.count - 16])
        check(cut.withUnsafeBytes { RemoteFrameCompression.decompress($0, limit: text.count) } == nil, "or to less")
    }
    // A mixed stream — compressible and not, under and over the thresholds,
    // split across reads — arrives whole, and both ends count it alike.
    let mixed: [[UInt8]] = (0 ..< 40).map { index in
        let size = [10, 900, 1500, 9000, 70000, 1_200_000][index % 6]
        return index % 3 == 0
            ? (0 ..< size).map { _ in UInt8.random(in: 0 ... 255) }
            : Array(text.prefix(size)) + [UInt8](repeating: 0x20, count: max(0, size - text.count))
    }
    let mixedStart = device.2().count
    queue.sync {
        for bytes in mixed {
            let event = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_data(event, "data", bytes, bytes.count)
            _ = server.send(.event, tag: 0, object: event)
        }
    }
    check(waitUntil(10) { device.2().count == mixedStart + mixed.count }, "a mixed stream of \(mixed.count) frames arrives")
    let mixedArrived = Array(device.2()[mixedStart...])
    check(
        zip(mixedArrived, mixed).allSatisfy { object, bytes in
            var count = 0
            guard let data = xpc_dictionary_get_data(object, "data", &count) else { return bytes.isEmpty }
            return count == bytes.count && Array(UnsafeRawBufferPointer(start: data, count: count)) == bytes
        },
        "every frame byte for byte, in order",
    )
    check(
        waitUntil { queue.sync { device.0.receivedByteCount == server.sentByteCount } },
        "with both ends counting the same window bytes",
    )

    // The host never takes a compressed frame: a device that sends one is cut.
    let pushy = connect(RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey))
    check(waitUntil { pushy.1() }, "another device link comes up")
    if !plainFrame.isEmpty {
        queue.sync { pushy.0.connection.send(content: Data(plainFrame), completion: .idempotent) }
        check(waitUntil { pushy.3() != nil }, "a compressed frame to a side that never offered it ends the link")
    }
}

let stranger = connect(RemoteTLS.Key(identity: Data("nobody".utf8), secret: Data(count: 32)))
check(waitUntil { stranger.3() != nil }, "an unknown key does not complete the handshake")
check(!stranger.1(), "and never reaches ready")

let pairing = connect(RemoteTLS.Key(identity: RemoteAccess.pairingIdentity, secret: RemoteAccess.pairingKey))
check(waitUntil { pairing.1() }, "the public pairing key completes the handshake (the exchange inside is the security)")

check(RemoteFrameConnectionTests.localAddresses(), "only local-network peers count as local")
if let neighbours = RemoteFrameConnectionTests.onLinkNeighbours() {
    check(
        neighbours.allSatisfy { RemoteNetwork.isLocal(.hostPort(host: NWEndpoint.Host($0), port: 1)) },
        "a global IPv6 address on this machine's own link counts as local (\(neighbours.joined(separator: ", ")))",
    )
} else {
    print("  skip a global IPv6 address on this machine's own link: it holds none")
}
let direct = RemoteFrameConnectionTests.directParameters()
check(direct.service && direct.local, "a direct connection keeps off tunnels and cellular")
check(!direct.relay, "a connection to the relay may go any way the system routes it")

check(
    RemoteAccess.isCompatible("1.4.0", with: "1.4.1") && RemoteAccess.isCompatible("1.4.3", with: "1.4.0"),
    "patch releases of one line talk to each other",
)
check(
    !RemoteAccess.isCompatible("1.5.0", with: "1.4.1") && !RemoteAccess.isCompatible("2.4.0", with: "1.4.0"),
    "another minor or major does not",
)
check(
    !RemoteAccess.isCompatible("", with: "1.4.1") && !RemoteAccess.isCompatible(nil, with: "1.4.1"),
    "nor a device too old to say its version",
)
check(
    RemoteAccess.isCompatible("1.3.0", with: RemoteAccess.unknownVersion) && RemoteAccess.isCompatible(RemoteAccess.unknownVersion, with: "1.4.1"),
    "a side that does not know its own version is not checked",
)
check(
    RemoteAccess.wireSpelling(of: "1.4.1") == "1.4.0" && RemoteAccess.wireSpelling(of: RemoteAccess.unknownVersion) == RemoteAccess.unknownVersion,
    "a patch release tells other devices its line with patch 0, which 1.4.0's whole-string check accepts",
)
check(RemoteAccess.lineDescription("1.4.1") == "1.4", "a mismatch names the release line")

print("output window")
// `RemoteOutputWindow` on simulated paths (OutputWindowPath.swift), each
// against a 1.6 device's link on the same path.
func compared(rate: Double, roundTrip: Double, seconds: Double = 40) -> (legacy: OutputWindowPath.Span, sized: OutputWindowPath.Span, legacyInFlight: UInt64, sizedInFlight: UInt64) {
    let legacy = OutputWindowPath(rate: rate, roundTrip: roundTrip, legacyDevice: true)
    let sized = OutputWindowPath(rate: rate, roundTrip: roundTrip)
    legacy.run(5)
    sized.run(5)
    return (legacy.run(seconds), sized.run(seconds), legacy.inFlight, sized.inFlight)
}
func kib(_ byteCount: UInt64) -> String {
    "\(byteCount / 1024) KiB"
}

for (rate, roundTrip) in [(1e6, 0.2), (20e6, 0.15), (20e6, 0.001)] {
    let path = OutputWindowPath(rate: rate, roundTrip: roundTrip, legacyDevice: true)
    check(
        path.run(30).onlyLegacyBand,
        "a 1.6 device's link stays at 1 MiB, resuming below 768 KiB (\(Int(rate / 1e6)) MB/s, \(Int(roundTrip * 1000)) ms)",
    )
}

let slow = compared(rate: 1e6, roundTrip: 0.2)
check(
    slow.sized.largestWindow <= 600 * 1024 && slow.sizedInFlight < slow.legacyInFlight * 2 / 3,
    "1 MB/s, 200 ms: twice the path and a receipt's spacing (\(kib(slow.sized.largestWindow))), not 1 MiB: a key waits behind \(kib(slow.sizedInFlight)), not \(kib(slow.legacyInFlight))",
)
check(
    slow.sized.throughput >= 0.96 * slow.legacy.throughput,
    "for no more than re-measuring the round trip costs (\(Int(slow.sized.throughput / slow.legacy.throughput * 100))% of 1.6's rate)",
)
let fat = compared(rate: 20e6, roundTrip: 0.15)
check(
    fat.sized.throughput >= 3 * fat.legacy.throughput && fat.sized.throughput >= 0.9 * 20e6,
    "20 MB/s, 150 ms: the window grows to the path (\(String(format: "%.1f", fat.sized.throughput / 1e6)) MB/s; 1.6's \(String(format: "%.1f", fat.legacy.throughput / 1e6)))",
)
let huge = compared(rate: 100e6, roundTrip: 0.15)
check(huge.sized.largestWindow == RemoteOutputWindow.maximumByteCount, "and no further than 8 MiB")
let short = compared(rate: 20e6, roundTrip: 0.001)
check(
    short.sized.smallestWindow == RemoteOutputWindow.minimumByteCount && short.sized.throughput >= 0.99 * short.legacy.throughput,
    "20 MB/s, 1 ms: never under 128 KiB, at 1.6's rate",
)

let idle = OutputWindowPath(rate: 1e6, roundTrip: 0.2)
idle.run(10)
let busyWindow = idle.window.byteCount
idle.hasOutput = false
let quiet = idle.run(60)
idle.hasOutput = true
check(
    quiet.smallestWindow == busyWindow && quiet.largestWindow == busyWindow && idle.run(3).throughput >= 0.9 * 1e6,
    "a minute without output leaves the window as it was, and output resumes at the path's rate",
)

let longer = OutputWindowPath(rate: 1e6, roundTrip: 0.1)
longer.run(10)
longer.roundTrip = 400_000_000
longer.run(10)
check(
    longer.run(20).throughput >= 0.9 * 1e6,
    "a path that gets four times longer (another download's queue) is sized for within 10 s, not shrunk from",
)
let slower = OutputWindowPath(rate: 4e6, roundTrip: 0.2)
slower.run(10)
slower.rate = 1e6
slower.run(20)
check(slower.run(10).largestWindow <= 600 * 1024, "a path that gets slower is sized down within 20 s")

print(failures == 0 ? "remote harness passed" : "remote harness: \(failures) failure(s)")
exit(failures == 0 ? 0 : 1)

enum RemoteFrameConnectionTests {
    static func localAddresses() -> Bool {
        func endpoint(_ host: String) -> NWEndpoint {
            .hostPort(host: NWEndpoint.Host(host), port: 1)
        }
        let local = ["10.0.0.2", "192.168.1.5", "172.20.0.1", "169.254.3.3", "127.0.0.1", "fe80::1", "fd00::5", "::1"]
        let remote = ["8.8.8.8", "172.32.0.1", "100.64.0.1", "2001:db8::1"]
        return local.allSatisfy { RemoteNetwork.isLocal(endpoint($0)) }
            && !remote.contains { RemoteNetwork.isLocal(endpoint($0)) }
    }

    /// Another address in the /64 of each global IPv6 address this machine
    /// holds on a broadcast interface — a neighbour on the same link — or
    /// nil when it holds none (a CI runner often has no IPv6).
    static func onLinkNeighbours() -> [String]? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return nil }
        defer { freeifaddrs(head) }
        var found: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let entry = cursor?.pointee {
            defer { cursor = entry.ifa_next }
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_POINTOPOINT == 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET6)
            else { continue }
            var bytes = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                withUnsafeBytes(of: $0.pointee.sin6_addr) { [UInt8]($0) }
            }
            guard bytes[0] & 0xE0 == 0x20 else { continue }
            bytes[15] ^= 0x5A
            bytes[14] ^= 0xA5
            if let address = IPv6Address(Data(bytes)) {
                found.append("\(address)")
            }
        }
        return found.isEmpty ? nil : found
    }

    static func directParameters() -> (service: Bool, local: Bool, relay: Bool) {
        func prohibits(_ endpoint: NWEndpoint) -> Bool {
            let parameters = RemoteTLS.parameters(keys: [])
            RemoteNetwork.keepOnLocalNetwork(parameters, to: endpoint)
            return parameters.prohibitedInterfaceTypes?.contains(.other) == true
                && parameters.prohibitedInterfaceTypes?.contains(.cellular) == true
        }
        return (
            prohibits(.service(name: "Host", type: RemoteAccess.serviceType, domain: "local.", interface: nil)),
            prohibits(.hostPort(host: "192.168.1.58", port: 46404)),
            prohibits(.hostPort(host: "relay.example.com", port: 46405))
                || prohibits(.hostPort(host: "203.0.113.9", port: 46405)),
        )
    }
}
