import CryptoKit
import Dispatch
import Foundation
import Network
import XPC

// The remote-access building blocks, on loopback and a free port —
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
let listener = try! NWListener(using: RemoteTLS.parameters(keys: serverKeys), on: ListenerPort.free())
var serverSide: RemoteFrameConnection?
var serverExporter: Data?
var serverReceived: [xpc_object_t] = []
var negotiatedSuite: UInt16 = 0
listener.newConnectionHandler = { connection in
    let frames = RemoteFrameConnection(connection: connection, queue: queue)
    frames.onReady = {
        serverExporter = RemoteTLS.exporterSecret(of: connection)
        if let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata {
            negotiatedSuite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata.securityProtocolMetadata)
                .rawValue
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
check(
    queue.sync { negotiatedSuite } == RemoteTLS.cipherSuite,
    "with ECDHE-PSK-CHACHA20-POLY1305 (0x\(String(queue.sync { negotiatedSuite }, radix: 16)))"
)
let clientExporter = queue.sync { RemoteTLS.exporterSecret(of: device.0.connection) }
check(
    clientExporter != nil && clientExporter == queue.sync { serverExporter },
    "both ends read the same exporter secret"
)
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
check(
    queue.sync { serverReceived.count == 1 && xpc_dictionary_get_count(serverReceived[0]) == 1 },
    "the frame arrives whole"
)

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
    check(
        waitUntil { queue.sync { serverReceived.count == framesBefore + 1 } },
        "past the receipt interval the device sends a receipt"
    )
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

    // 1.7 acknowledges as 1.6 does, every 256 KiB, so a 1.6 host's link
    // runs as it did, and names that spacing, which a 1.6 host never reads
    // and a 1.7 host takes as leave to size the window to the path.
    /// The receipt `byteCount` more bytes bring, if any, and whether it
    /// names every byte received, the spacing, and nothing else.
    func acknowledgement(after byteCount: Int) -> Bool? {
        let event = xpc_dictionary_create(nil, nil, 0)
        let bytes = [UInt8](repeating: 0x43, count: byteCount)
        xpc_dictionary_set_data(event, "data", bytes, bytes.count)
        queue.sync { _ = server.send(.event, tag: 0, object: event) }
        let sent = queue.sync { server.sentByteCount }
        guard waitUntil(5, { queue.sync { device.0.receivedByteCount == sent } }) else { return nil }
        let before = queue.sync { serverReceived.count }
        queue.sync { device.0.acknowledgeReceived() }
        guard waitUntil(0.5, { queue.sync { serverReceived.count > before } }) else { return nil }
        let receipt = queue.sync { serverReceived.last! }
        return xpc_dictionary_get_uint64(receipt, iGhostVTWireKey.operation) == iGhostVTOperation.ping.rawValue
            && xpc_dictionary_get_uint64(receipt, iGhostVTWireKey.received) == sent
            && xpc_dictionary_get_uint64(receipt, iGhostVTWireKey.receiptByteCount) == RemoteAccess.linkReceiptByteCount
            && xpc_dictionary_get_count(receipt) == 4
    }
    check(acknowledgement(after: 200_000) == nil, "200 KB on, no receipt yet, as 1.6")
    check(acknowledgement(after: 70000) == true, "270 KB on, a receipt naming every byte and 1.6's 256 KiB spacing")
}

checkFalseStart()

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
    check(
        count == text.count && bytes.map { Array(UnsafeRawBufferPointer(start: $0, count: count)) == text } == true,
        "and unpacks to exactly what was sent"
    )
    let wire = queue.sync { device.0.receivedWireByteCount } - before.0
    check(wire < UInt64(text.count / 4), "in a fraction of the bytes (\(wire) B for \(text.count) B)")
    check(
        waitUntil { queue.sync { device.0.receivedByteCount == server.sentByteCount } },
        "and both ends count it for the link window as the plain frame it stands for",
    )
    check(
        queue.sync { device.0.receivedByteCount } - queue.sync { device.0.receivedWireByteCount }
            > UInt64(text.count / 2),
        "so the window bounds terminal output, not wire bytes",
    )
    var plainFrame: [UInt8] = []
    check(
        RemoteFrameCompression.frame(kind: .event, tag: 0, payload: [UInt8](repeating: 7, count: 0)) == nil,
        "an empty payload is not compressed"
    )
    let random = (0 ..< 64 * 1024).map { _ in UInt8.random(in: 0 ... 255) }
    check(RemoteFrameCompression.frame(kind: .event, tag: 0, payload: random) == nil, "nor one that does not shrink")
    if let frame = RemoteFrameCompression.frame(kind: .event, tag: 9, payload: text) {
        plainFrame = frame
        let body = frame.withUnsafeBytes { UnsafeRawBufferPointer(rebasing: $0[IOWire.headerByteCount...]) }
        check(
            RemoteFrameCompression.decompress(body, limit: text.count) == text,
            "a body unpacks within its own length"
        )
        check(
            RemoteFrameCompression.decompress(body, limit: text.count - 1) == nil,
            "and one claiming more than the limit is refused before decoding"
        )
        var lying = Array(frame[IOWire.headerByteCount...])
        lying.withUnsafeMutableBytes {
            $0.storeBytes(of: UInt32(text.count - 1).littleEndian, toByteOffset: 0, as: UInt32.self)
        }
        check(
            lying.withUnsafeBytes { RemoteFrameCompression.decompress($0, limit: text.count) } == nil,
            "as is one that unpacks to more than it says"
        )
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
    check(
        waitUntil(10) { device.2().count == mixedStart + mixed.count },
        "a mixed stream of \(mixed.count) frames arrives"
    )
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
    RemoteAccess.isCompatible("1.3.0", with: RemoteAccess.unknownVersion)
        && RemoteAccess.isCompatible(RemoteAccess.unknownVersion, with: "1.4.1"),
    "a side that does not know its own version is not checked",
)
check(
    RemoteAccess.wireSpelling(of: "1.4.1") == "1.4.0"
        && RemoteAccess.wireSpelling(of: RemoteAccess.unknownVersion) == RemoteAccess.unknownVersion,
    "a patch release tells other devices its line with patch 0, which 1.4.0's whole-string check accepts",
)
check(RemoteAccess.lineDescription("1.4.1") == "1.4", "a mismatch names the release line")

print("output window")
// `RemoteOutputWindow` on simulated paths (OutputWindowPath.swift), each
// against a 1.6 device's link on the same path.
for (rate, roundTrip) in [(1e6, 0.2), (20e6, 0.15), (20e6, 0.001)] {
    let path = OutputWindowPath(rate: rate, roundTrip: roundTrip, legacyDevice: true)
    check(
        path.run(30).onlyLegacyBand,
        "a 1.6 device's link stays at 1 MiB, resuming below 768 KiB (\(Int(rate / 1e6)) MB/s, \(Int(roundTrip * 1000)) ms)",
    )
}

/// A path for a 1.7 device: receipts up to `jitter` seconds late, the
/// device not reading for `stall` of every `stallEvery`, frames of any size.
func path(
    _ rate: Double,
    _ roundTrip: Double,
    jitter: Double = 0,
    stall: Double = 0,
    every stallEvery: Double = 0,
    varied: Bool = false
) -> OutputWindowPath {
    let path = OutputWindowPath(rate: rate, roundTrip: roundTrip)
    path.receiptJitter = UInt64(jitter * 1e9)
    path.stall = UInt64(stall * 1e9)
    path.stallEvery = UInt64(stallEvery * 1e9)
    path.variedFrames = varied
    return path
}

// Paths 1.6's window keeps busy — late receipts, a device that stalls,
// frames of every size: a 1.7 device's link stays exactly as a 1.6 device's.
for (name, busy) in [
    ("1 MB/s, 200 ms", path(1e6, 0.2)),
    ("75 KB/s, 700 ms", path(75e3, 0.7)),
    ("5 MB/s, 100 ms", path(5e6, 0.1)),
    ("6 MB/s, 80 ms", path(6e6, 0.08)),
    ("6 MB/s, 50 ms, receipts up to 50 ms late", path(6e6, 0.05, jitter: 0.05)),
    ("3 MB/s, 50 ms, receipts up to 100 ms late, frames of any size", path(3e6, 0.05, jitter: 0.1, varied: true)),
    ("30 MB/s, 2 ms, receipts up to 20 ms late", path(30e6, 0.002, jitter: 0.02)),
    ("8 MB/s, 50 ms, the device stalling 30 ms in 100", path(8e6, 0.05, stall: 0.03, every: 0.1, varied: true)),
    ("2 MB/s, 20 ms, the device stalling 1 s in 5", path(2e6, 0.02, stall: 1, every: 5)),
] {
    check(
        busy.run(60).onlyLegacyBand,
        "a 1.7 device's link stays at 1.6's window where that keeps the path busy (\(name))"
    )
}

/// 1.6's and a 1.7 device's link on the same path, after `settling` seconds.
func compared(
    rate: Double,
    roundTrip: Double,
    varied: Bool = false,
    settling: Double = 5,
    seconds: Double = 40
) -> (legacy: OutputWindowPath.Span, sized: OutputWindowPath.Span) {
    let legacy = OutputWindowPath(rate: rate, roundTrip: roundTrip, legacyDevice: true)
    let sized = path(rate, roundTrip, varied: varied)
    legacy.variedFrames = varied
    legacy.run(settling)
    sized.run(settling)
    return (legacy.run(seconds), sized.run(seconds))
}
func rate(_ span: OutputWindowPath.Span) -> String {
    String(format: "%.1f MB/s", span.throughput / 1e6)
}

let fat = compared(rate: 20e6, roundTrip: 0.15, varied: true)
check(
    fat.sized.throughput >= 3 * fat.legacy.throughput && fat.sized.throughput >= 0.95 * 20e6,
    "20 MB/s, 150 ms, frames of any size: the window widens to the path (\(rate(fat.sized)); 1.6's \(rate(fat.legacy)))",
)
let wide = compared(rate: 20e6, roundTrip: 0.05)
check(
    wide.sized.throughput >= 0.95 * 20e6 && wide.sized.largestWindow < 2 << 20,
    "20 MB/s, 50 ms: to what keeps it busy (\(rate(wide.sized)); 1.6's \(rate(wide.legacy))), and not past it (\(wide.sized.largestWindow >> 10) KiB)",
)
let huge = compared(rate: 100e6, roundTrip: 0.15)
check(huge.sized.largestWindow == RemoteOutputWindow.maximumByteCount, "and no further than 8 MiB")

// Output that stops and starts again: never slower than 1.6's in any
// half second, and back at the path's rate within 3 s.
let idle = path(20e6, 0.15)
let idleLegacy = OutputWindowPath(rate: 20e6, roundTrip: 0.15, legacyDevice: true)
for link in [idle, idleLegacy] {
    link.run(10)
    link.hasOutput = false
    link.run(60)
    link.hasOutput = true
}
let resumed = (0 ..< 6).map { _ in (idle.run(0.5).throughput, idleLegacy.run(0.5).throughput) }
check(
    resumed.allSatisfy { $0.0 >= 0.95 * $0.1 } && idle.run(10).throughput >= 0.95 * 20e6,
    "output after a minute without any starts at no less than 1.6's rate (\(resumed.map { String(format: "%.1f", $0.0 / 1e6) }.joined(separator: ", ")) MB/s a half second) and is back at the path's within 3 s",
)

// Floods of 4 s, 2 s apart, as a build log comes: each widens as the first
// did, however many came before.
let floods = path(20e6, 0.15, varied: true)
let floodsLegacy = OutputWindowPath(rate: 20e6, roundTrip: 0.15, legacyDevice: true)
floodsLegacy.variedFrames = true
let gains = (0 ..< 8).map { _ in
    let gain = floods.run(4).throughput / floodsLegacy.run(4).throughput
    for link in [floods, floodsLegacy] {
        link.hasOutput = false
        link.run(2)
        link.hasOutput = true
    }
    return gain
}
check(
    gains.allSatisfy { $0 >= 2.5 },
    "20 MB/s, 150 ms, eight floods with pauses: each at 2.5× 1.6's rate or more (\(gains.map { String(format: "%.1f", $0) }.joined(separator: ", ")))",
)

let shorter = path(20e6, 0.15)
shorter.run(10)
shorter.roundTrip = 20_000_000
shorter.run(10)
check(
    shorter.run(10).largestWindow == RemoteAccess.linkWindowByteCount,
    "a path whose round trip shortens is back to 1.6's window within 10 s"
)
for slowerRate in [2e6, 150e3] {
    let slower = path(20e6, 0.15)
    slower.run(10)
    slower.rate = slowerRate
    slower.run(5)
    check(
        slower.run(20).largestWindow == RemoteAccess.linkWindowByteCount,
        "and so is one that slows to \(slowerRate >= 1e6 ? "\(Int(slowerRate / 1e6)) MB/s" : "\(Int(slowerRate / 1e3)) KB/s") within 5 s",
    )
}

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
