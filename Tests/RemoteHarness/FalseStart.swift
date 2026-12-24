import Dispatch
import Foundation
import Network
import XPC

// TLS False Start (`RemoteTLS.parameters(falseStart:)`) on the wire: a
// relay-like hop between a client and a listener notes every TLS record
// in the order it reached the hop, and passes each on `hopDelay` later, as
// a relay a little way off would. In a full TLS 1.2 handshake the host
// sends its ChangeCipherSpec only once the client's Finished is in, so a
// client record of application data seen before it left with that
// Finished: a round trip sooner. A host as 1.7.0 (462) built it —
// `parameters(keys:)`, no ALPN — must see the handshake 462 always saw.

/// What the hop saw of one connection.
struct TLSTrace {
    enum Record: Equatable {
        case clientHello(extensions: [UInt16])
        /// The protocol the host's ALPN extension names, if it has one.
        case serverHello(alpn: String?)
        case serverKeyExchange
        case changeCipherSpec(fromClient: Bool)
        case applicationData(fromClient: Bool)
        case other
    }

    var records: [Record] = []

    /// A full handshake, not a resumed one.
    var isFull: Bool {
        records.contains(.serverKeyExchange)
    }

    /// The client's first bytes left with its Finished.
    var clientDataBeforeServerFinished: Bool {
        guard let data = records.firstIndex(of: .applicationData(fromClient: true)),
              let finished = records.firstIndex(of: .changeCipherSpec(fromClient: false))
        else { return false }
        return data < finished
    }

    var sawServerHello: Bool {
        records.contains { if case .serverHello = $0 { true } else { false } }
    }

    var alpn: String? {
        for record in records {
            if case let .serverHello(alpn) = record {
                return alpn
            }
        }
        return nil
    }

    var clientHelloExtensions: [UInt16]? {
        for record in records {
            if case let .clientHello(extensions) = record {
                return extensions
            }
        }
        return nil
    }
}

/// A loopback TCP hop to `target` that notes the TLS records crossing it.
final class TracingHop: @unchecked Sendable {
    /// Each way: long enough that a client which waits for the host's
    /// Finished cannot have its next record at the hop before the host's
    /// ChangeCipherSpec, and one which does not always has.
    static let hopDelay: TimeInterval = 0.05

    private let queue = DispatchQueue(label: "remote-harness.tracing-hop")
    private let target: NWEndpoint
    private let listener: NWListener
    private var connections: [NWConnection] = []
    private var trace = TLSTrace()
    /// Per direction: bytes of a record not yet whole, and whether that
    /// side's ChangeCipherSpec went by (after it, handshake is encrypted).
    private var pending: [Bool: [UInt8]] = [true: [], false: []]
    private var isEncrypted: [Bool: Bool] = [true: false, false: false]
    private(set) var port: NWEndpoint.Port!

    init(to target: NWEndpoint) {
        self.target = target
        listener = try! NWListener(using: .tcp, on: ListenerPort.free())
        var isListening = false
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                isListening = true
            }
        }
        listener.start(queue: queue)
        _ = waitUntil { self.queue.sync { isListening } }
        port = listener.port
    }

    var recorded: TLSTrace {
        queue.sync { trace }
    }

    private func accept(_ client: NWConnection) {
        let upstream = NWConnection(to: target, using: .tcp)
        connections += [client, upstream]
        client.start(queue: queue)
        upstream.start(queue: queue)
        pump(client, to: upstream, fromClient: true)
        pump(upstream, to: client, fromClient: false)
    }

    private func pump(_ from: NWConnection, to: NWConnection, fromClient: Bool) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                note(data, fromClient: fromClient)
                queue.asyncAfter(deadline: .now() + Self.hopDelay) {
                    to.send(content: data, completion: .contentProcessed { _ in })
                }
            }
            if isComplete || error != nil {
                queue.asyncAfter(deadline: .now() + Self.hopDelay) { to.cancel() }
                return
            }
            pump(from, to: to, fromClient: fromClient)
        }
    }

    private func note(_ data: Data, fromClient: Bool) {
        var bytes = pending[fromClient]! + [UInt8](data)
        while bytes.count >= 5 {
            let length = Int(bytes[3]) << 8 | Int(bytes[4])
            guard bytes.count >= 5 + length else { break }
            let type = bytes[0]
            let body = Array(bytes[5 ..< 5 + length])
            bytes.removeFirst(5 + length)
            switch type {
            case 20:
                isEncrypted[fromClient] = true
                trace.records.append(.changeCipherSpec(fromClient: fromClient))
            case 22 where isEncrypted[fromClient] == false:
                noteHandshake(body)
            case 23:
                trace.records.append(.applicationData(fromClient: fromClient))
            default:
                trace.records.append(.other)
            }
        }
        pending[fromClient] = bytes
    }

    /// Plaintext handshake messages: each a type, a 24-bit length, a body.
    private func noteHandshake(_ record: [UInt8]) {
        var offset = 0
        while record.count - offset >= 4 {
            let type = record[offset]
            let length = Int(record[offset + 1]) << 16 | Int(record[offset + 2]) << 8 | Int(record[offset + 3])
            let body = Array(record[min(record.count, offset + 4) ..< min(record.count, offset + 4 + length)])
            offset += 4 + length
            switch type {
            case 1: trace.records.append(.clientHello(extensions: Self.extensions(ofClientHello: body).map(\.type)))
            case 2: trace.records.append(.serverHello(alpn: Self.alpn(ofServerHello: body)))
            case 12: trace.records.append(.serverKeyExchange)
            default: trace.records.append(.other)
            }
        }
    }

    private static func extensions(ofClientHello body: [UInt8]) -> [(type: UInt16, data: [UInt8])] {
        extensions(of: body, isClientHello: true)
    }

    /// The protocol named in the ServerHello's ALPN extension (16).
    private static func alpn(ofServerHello body: [UInt8]) -> String? {
        // A list's length, then one name's: its length and bytes.
        guard let data = extensions(of: body, isClientHello: false).first(where: { $0.type == 16 })?.data,
              data.count >= 3, Int(data[2]) + 3 <= data.count
        else { return nil }
        return String(decoding: data[3 ..< 3 + Int(data[2])], as: UTF8.self)
    }

    private static func extensions(of body: [UInt8], isClientHello: Bool) -> [(type: UInt16, data: [UInt8])] {
        var offset = 2 + 32
        func byte() -> Int {
            defer { offset += 1 }
            return offset < body.count ? Int(body[offset]) : 0
        }
        func short() -> Int {
            byte() << 8 | byte()
        }
        offset += byte() // session id
        if isClientHello {
            offset += short() // cipher suites
            offset += byte() // compression methods
        } else {
            offset += 3 // the cipher suite, the compression method
        }
        let end = min(body.count, offset + 2 + short())
        var found: [(type: UInt16, data: [UInt8])] = []
        while offset + 4 <= end {
            let type = UInt16(short())
            let length = short()
            found.append((type, Array(body[min(offset, body.count) ..< min(offset + length, body.count)])))
            offset += length
        }
        return found
    }

    func stop() {
        queue.sync {
            for connection in connections {
                connection.cancel()
            }
            listener.cancel()
        }
    }
}

/// One connection from a client to a listener, each built as named, through
/// a `TracingHop`: the hello-like first frame's answer, what TLS agreed,
/// and the trace.
func falseStartTrace(
    clientFalseStart: Bool,
    listener listenerParameters: NWParameters,
) -> (answered: Bool, exportersMatch: Bool, trace: TLSTrace) {
    let queue = DispatchQueue(label: "remote-harness.false-start")
    let key = RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey)
    let listener = try! NWListener(using: listenerParameters, on: ListenerPort.free())
    var serverExporter: Data?
    var isListening = false
    var server: RemoteFrameConnection?
    listener.newConnectionHandler = { connection in
        let frames = RemoteFrameConnection(connection: connection, queue: queue)
        frames.onReady = { serverExporter = RemoteTLS.exporterSecret(of: connection) }
        frames.onFrame = { header, _ in
            let reply = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_string(reply, "echo", "pong")
            frames.send(.reply, tag: header.tag, object: reply)
        }
        server = frames
        frames.start()
    }
    listener.stateUpdateHandler = { state in
        if case .ready = state {
            isListening = true
        }
    }
    listener.start(queue: queue)
    _ = waitUntil { queue.sync { isListening } }
    let hop = TracingHop(to: .hostPort(host: "127.0.0.1", port: listener.port!))
    let parameters = RemoteTLS.parameters(keys: [key], serverName: UUID().uuidString, falseStart: clientFalseStart)
    let frames = RemoteFrameConnection(
        connection: NWConnection(host: "127.0.0.1", port: hop.port, using: parameters),
        queue: queue,
    )
    var answered = false
    var clientExporter: Data?
    frames.onReady = {
        clientExporter = RemoteTLS.exporterSecret(of: frames.connection)
        // Sent the moment TLS says ready, as a link sends its hello.
        let hello = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(hello, "say", "hello")
        frames.send(.request, tag: 1, object: hello)
    }
    frames.onFrame = { _, _ in answered = true }
    frames.start()
    _ = waitUntil { queue.sync { answered } }
    let result = queue.sync {
        (answered, clientExporter != nil && clientExporter == serverExporter)
    }
    let trace = hop.recorded
    queue.sync {
        frames.close(reason: "done")
        server?.close(reason: "done")
        listener.cancel()
    }
    hop.stop()
    return (result.0, result.1, trace)
}

func checkFalseStart() {
    let keys = [
        RemoteTLS.Key(identity: RemoteAccess.pairingIdentity, secret: RemoteAccess.pairingKey),
        RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey),
    ]
    let alpnExtension: UInt16 = 16

    print("tls false start: an app's link and a host after 1.7.0 (462)")
    let both = falseStartTrace(clientFalseStart: true, listener: RemoteTLS.listenerParameters(keys: keys))
    check(both.answered && both.exportersMatch, "the first frame is answered, both ends with the same exporter secret")
    check(both.trace.alpn == RemoteTLS.applicationProtocol, "they agree on \(RemoteTLS.applicationProtocol)")
    check(both.trace.isFull, "in a full handshake")
    check(
        both.trace.clientDataBeforeServerFinished,
        "and the first frame leaves with the client's Finished, a round trip sooner"
    )

    print("tls false start: an app's link and a host as 1.7.0 (462)")
    let oldHost = falseStartTrace(clientFalseStart: true, listener: RemoteTLS.parameters(keys: keys))
    check(
        oldHost.answered && oldHost.exportersMatch,
        "the first frame is answered, both ends with the same exporter secret"
    )
    check(oldHost.trace.sawServerHello && oldHost.trace.alpn == nil, "nothing is agreed")
    check(oldHost.trace.isFull, "in a full handshake")
    check(
        !oldHost.trace.clientDataBeforeServerFinished,
        "and the client waits for the host's Finished, as it always did"
    )

    print("tls false start: a client as 1.7.0 (462) and a host after it")
    let oldClient = falseStartTrace(clientFalseStart: false, listener: RemoteTLS.listenerParameters(keys: keys))
    check(
        oldClient.answered && oldClient.exportersMatch,
        "the first frame is answered, both ends with the same exporter secret"
    )
    check(oldClient.trace.sawServerHello && oldClient.trace.alpn == nil, "nothing is agreed")
    check(!oldClient.trace.clientDataBeforeServerFinished, "and the client waits for the host's Finished")

    print("tls false start: what a host as 1.7.0 (462) sees from each client")
    let both462 = falseStartTrace(clientFalseStart: false, listener: RemoteTLS.parameters(keys: keys))
    let offered = oldHost.trace.clientHelloExtensions ?? []
    let plain = both462.trace.clientHelloExtensions ?? []
    print("        ClientHello extensions: \(plain) as 462, \(offered) from an app's link")
    check(!plain.isEmpty && !plain.contains(alpnExtension), "a client as 462 offers no ALPN")
    check(offered.filter { $0 != alpnExtension } == plain, "an app's link offers the same, and ALPN")
    let flights = { (trace: TLSTrace) in trace.records.filter { if case .clientHello = $0 { false } else { true } } }
    check(flights(oldHost.trace) == flights(both462.trace), "and every record after it goes as between two 462 ends")
}
