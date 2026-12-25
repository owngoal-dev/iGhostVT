import Dispatch
import Foundation
import Network
import XPC

// Which path a remote link (RemoteDaemonLink) settles on, direct or
// through the relay, when a connection is through TLS but the host on it
// does not answer: TLS can say ready before the host has shown it holds the
// key (False Start), so a link chooses a path only once the host's first
// frame arrives on it. Here the "relay" is a second loopback listener.

/// A TLS-PSK listener standing in for a host, or for something at its
/// address that is not it.
final class RaceHost: @unchecked Sendable {
    enum Behavior {
        /// Answers every request, after `delay`.
        case answers(after: TimeInterval)
        /// Answers none until `answerHeld()`, then those and every other.
        case holdsAnswers
        /// Closes the connection once TLS is through, before reading.
        case closesWhenThrough
        /// Holds its answers, but for a ping's: the remote helper answers
        /// those itself, however busy the daemon behind it is.
        case holdsAllButPings
        /// Reads, and answers nothing.
        case silent
    }

    final class Client {
        let frames: RemoteFrameConnection
        var operations: [UInt64] = []
        var isReady = false
        var isClosed = false
        var closedAt: Date?
        let connectedAt = Date()

        init(frames: RemoteFrameConnection) {
            self.frames = frames
        }
    }

    let queue = DispatchQueue(label: "link-switch.race-host")
    private let behavior: Behavior
    private let listener: NWListener
    private(set) var endpoint: NWEndpoint!
    /// Confined to `queue`, as is `held`: the answers not sent yet.
    private(set) var clients: [Client] = []
    private var held: [() -> Void]? = []

    /// `keys` defaults to the paired device's; `namesProtocol` makes it a
    /// listener from after 1.7.0 (462), which lets a client False Start.
    init(_ behavior: Behavior, keys: [RemoteTLS.Key]? = nil, namesProtocol: Bool) {
        self.behavior = behavior
        let keys = keys ?? [RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey)]
        let parameters = namesProtocol ? RemoteTLS.listenerParameters(keys: keys) : RemoteTLS.parameters(keys: keys)
        listener = try! NWListener(using: parameters, on: ListenerPort.free())
        let isListening = Locked(false)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                isListening.value = true
            }
        }
        listener.start(queue: queue)
        _ = waitUntil(5) { isListening.value }
        endpoint = .hostPort(host: "127.0.0.1", port: listener.port!)
    }

    private func accept(_ connection: NWConnection) {
        let frames = RemoteFrameConnection(connection: connection, queue: queue)
        let client = Client(frames: frames)
        clients.append(client)
        frames.onClosed = { _ in
            client.isClosed = true
            client.closedAt = Date()
        }
        frames.onReady = { [behavior] in
            client.isReady = true
            switch behavior {
            case .closesWhenThrough:
                frames.close(reason: "not answering")
            case .answers, .holdsAnswers, .holdsAllButPings, .silent:
                break
            }
        }
        frames.onFrame = { [weak self] header, object in
            let operation = xpc_dictionary_get_uint64(object, iGhostVTWireKey.operation)
            client.operations.append(operation)
            guard let self, header.tag != 0 else { return }
            let delay: TimeInterval
            switch behavior {
            case let .answers(after):
                delay = after
            case .holdsAnswers where held == nil,
                 .holdsAllButPings where held == nil || operation == iGhostVTOperation.ping.rawValue:
                delay = 0
            case .closesWhenThrough, .holdsAnswers, .holdsAllButPings, .silent:
                delay = .infinity
            }
            let reply = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.version, iGhostVTProtocol.version)
            xpc_dictionary_set_int64(reply, iGhostVTWireKey.code, iGhostVTReplyCode.success.rawValue)
            let answer = { _ = frames.send(.reply, tag: header.tag, object: reply) }
            guard delay.isFinite else {
                held?.append(answer)
                return
            }
            queue.asyncAfter(deadline: .now() + delay, execute: answer)
        }
        frames.start()
    }

    var connectionCount: Int {
        queue.sync { clients.count }
    }

    var isThrough: Bool {
        queue.sync { clients.first?.isReady == true }
    }

    func answerHeld() {
        queue.sync {
            held?.forEach { $0() }
            held = nil
        }
    }

    /// Closes its connections, as something that is not the host would.
    func dropConnections() {
        queue.sync {
            for client in clients {
                client.frames.close(reason: "dropped")
            }
        }
    }

    var firstOperations: [UInt64?] {
        queue.sync { clients.map(\.operations.first) }
    }

    func stop() {
        queue.sync {
            for client in clients {
                client.frames.close(reason: "done")
            }
            listener.cancel()
        }
    }
}

/// A TCP hop that holds every byte `oneWay` seconds each way, so a path's
/// TLS takes the time a far one would. One that stalls lets through so many
/// of a client's flights (`passing`) — the ClientHello is the first, and
/// without False Start the rest of the handshake the second — and keeps what
/// follows until `release`. As TCP does, it delivers that though the client
/// has closed by then, but not if the client reset the connection; one that
/// `keepsAfterReset`, as a proxy on the way may, delivers it even so.
final class DelayHop: @unchecked Sendable {
    private final class Line {
        var passed = 0
        var kept: [() -> Void] = []
    }

    private let queue = DispatchQueue(label: "link-switch.delay-hop")
    private let target: NWEndpoint
    private let oneWay: TimeInterval
    private let passing: Int
    private let keepsAfterReset: Bool
    private var isReleased = false
    private var lines: [Line] = []
    private let listener: NWListener
    private var connections: [NWConnection] = []
    /// The first bytes of each connection from the client, its ClientHello,
    /// in the order they came.
    private var firstBytes: [Data] = []
    private(set) var endpoint: NWEndpoint!

    init(to target: NWEndpoint, oneWay: TimeInterval, passing: Int = .max, keepsAfterReset: Bool = false) {
        self.target = target
        self.oneWay = oneWay
        self.passing = passing
        self.keepsAfterReset = keepsAfterReset
        listener = try! NWListener(using: .tcp, on: ListenerPort.free())
        let isListening = Locked(false)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                isListening.value = true
            }
        }
        listener.start(queue: queue)
        _ = waitUntil(5) { isListening.value }
        endpoint = .hostPort(host: "127.0.0.1", port: listener.port!)
    }

    private func accept(_ client: NWConnection) {
        let upstream = NWConnection(to: target, using: .tcp)
        connections += [client, upstream]
        client.start(queue: queue)
        upstream.start(queue: queue)
        let line = Line()
        lines.append(line)
        pump(client, to: upstream, line: line)
        pump(upstream, to: client)
    }

    /// Whether a connection's bytes are waiting for `release`.
    var isKeeping: Bool {
        queue.sync { lines.contains { !$0.kept.isEmpty } }
    }

    /// Delivers what it kept, and everything from now on.
    func release() {
        queue.sync {
            isReleased = true
            for line in lines {
                line.kept.forEach { $0() }
                line.kept.removeAll()
            }
        }
    }

    /// Whether each connection offered `RemoteTLS.applicationProtocol`,
    /// which a ClientHello names in the clear.
    var offeredProtocol: [Bool] {
        queue.sync { firstBytes.map { $0.range(of: Data(RemoteTLS.applicationProtocol.utf8)) != nil } }
    }

    /// `line`: the client's, for what it sends.
    private func pump(_ from: NWConnection, to: NWConnection, line: Line? = nil) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            let delay = DispatchTime.now() + oneWay
            let keeps = !isReleased && line.map { $0.passed >= self.passing } == true
            let pass = { [queue] (action: @escaping () -> Void) in
                if keeps {
                    line?.kept.append(action)
                } else {
                    queue.asyncAfter(deadline: delay, execute: action)
                }
            }
            if let data, !data.isEmpty {
                if line?.passed == 0 {
                    firstBytes.append(data)
                }
                line?.passed += 1
                pass { to.send(content: data, completion: .contentProcessed { _ in }) }
            }
            if error != nil {
                // One that keeps it has yet to notice, too.
                guard !keepsAfterReset else { return }
                line?.kept.removeAll()
                // A cancel drops what the connection has yet to take, which
                // came before the reset.
                queue.asyncAfter(deadline: delay) {
                    to.send(
                        content: nil,
                        contentContext: .finalMessage,
                        completion: .contentProcessed { _ in to.cancel() }
                    )
                }
                return
            }
            if isComplete {
                pass { to.send(content: nil, contentContext: .finalMessage, completion: .contentProcessed { _ in }) }
                return
            }
            pump(from, to: to, line: line)
        }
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

/// A link that says hello, timed, with whether it was lost.
func raceHello() -> (
    link: RemoteDaemonLink,
    answer: Locked<(at: Date, isSuccess: Bool)?>,
    isLost: Locked<Bool>,
    start: Date
) {
    let link = RemoteDaemonLink(hostID: hostID, queue: DispatchQueue(label: "link-switch.race-link"))!
    let isLost = Locked(false)
    link.activate { event in
        if case .lost = event {
            isLost.value = true
        }
    }
    let start = Date()
    return (link, request(link, .hello), isLost, start)
}

/// Direct is `direct`, at the address Bonjour gives (relay dialled 1 s
/// later), the relay `relay`.
func race(direct: NWEndpoint, relay: NWEndpoint) {
    RemotePathMemory.noteDirectAnswered(to: LoopbackHost.paired!, on: RemotePathMemory.network)
    LoopbackHost.endpoint = direct
    RelayConfigurationStore.current = relayConfiguration(to: relay)
}

/// TLS on an OS that has no secret to give under False Start, whose ready
/// comes before the host's Finished. Only a connection that agreed on
/// `RemoteTLS.applicationProtocol` False Starts.
func secretAfterFinishedOnly(_ connection: NWConnection) -> Data? {
    let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
    if let metadata, sec_protocol_metadata_get_negotiated_protocol(metadata.securityProtocolMetadata) != nil {
        return nil
    }
    return RemoteTLS.exporterSecret(of: connection)
}

/// The secret a hello's proof needs is missing when TLS says ready: not
/// seen on macOS 27 and iOS 26, not ruled out on anything older.
func runSecretAtReadyCases() {
    let hello = iGhostVTOperation.hello.rawValue
    let hasMark = { RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network) }
    func onSuchAnOS(_ body: () -> Void) {
        RemoteDaemonLink.exporterSecret = secretAfterFinishedOnly
        RemoteDaemonLink.falseStarts = true
        body()
        RemoteDaemonLink.exporterSecret = RemoteTLS.exporterSecret(of:)
        RemoteDaemonLink.falseStarts = true
    }

    for isDirect in [true, false] {
        print("path-race: no secret as TLS is through, \(isDirect ? "direct" : "the relay") the only path")
        onSuchAnOS {
            let host = RaceHost(.answers(after: 0), namesProtocol: true)
            let hop = DelayHop(to: host.endpoint, oneWay: 0.02)
            race(direct: hop.endpoint, relay: hop.endpoint)
            if isDirect {
                RelayConfigurationStore.current = nil
            } else {
                LoopbackHost.endpoint = nil
            }
            let (link, answer, isLost, _) = raceHello()
            check(waitUntil(promptly) { answer.value != nil }, "the hello is answered")
            check(answer.value?.isSuccess == true && !isLost.value, "by the host, and the link is up")
            check(host.firstOperations == [nil, hello], "over a second connection, the first having carried nothing")
            check(waitUntil(promptly) { host.read { $0.clients.first?.isClosed == true } }, "and being closed")
            check(!hasMark(), "with no mark against direct")
            let (next, nextAnswer, _, _) = raceHello()
            check(waitUntil(promptly) { nextAnswer.value?.isSuccess == true }, "the next link's hello is answered")
            check(host.firstOperations == [nil, hello, hello], "over its first connection")
            check(hop.offeredProtocol == [true, false, false], "only the very first offered to False Start")
            link.cancel()
            next.cancel()
            hop.stop()
            host.stop()
        }
    }

    print("path-race: no secret as TLS is through, on either of two paths")
    onSuchAnOS {
        let direct = RaceHost(.answers(after: 0), namesProtocol: true)
        let relay = RaceHost(.answers(after: 0), namesProtocol: true)
        race(direct: direct.endpoint, relay: relay.endpoint)
        let (link, answer, isLost, _) = raceHello()
        check(waitUntil(promptly) { answer.value != nil }, "the hello is answered")
        check(answer.value?.isSuccess == true && !isLost.value, "by the host, and the link is up")
        check(
            direct.firstOperations == [nil, hello] && relay.connectionCount == 0,
            "directly, within direct's head start"
        )
        check(!hasMark(), "with no mark against direct")
        link.cancel()
        direct.stop()
        relay.stop()
    }

    print("path-race: no secret as TLS is through on direct, the relay already dialled")
    onSuchAnOS {
        // Direct is through well after the relay's 1 s, and once more 3.2 s
        // later; the relay, dialled meanwhile, is through in between.
        let direct = RaceHost(.answers(after: 0), namesProtocol: true)
        let relay = RaceHost(.answers(after: 0), namesProtocol: true)
        let farDirect = DelayHop(to: direct.endpoint, oneWay: 0.8)
        let farRelay = DelayHop(to: relay.endpoint, oneWay: 0.25)
        race(direct: farDirect.endpoint, relay: farRelay.endpoint)
        let (link, answer, _, _) = raceHello()
        check(waitUntil(5 + promptly) { answer.value?.isSuccess == true }, "the hello is answered")
        check(relay.firstOperations.contains(hello), "through the relay, through first")
        check(!hasMark(), "with no mark against direct, dialled again without a head start")
        link.cancel()
        farDirect.stop()
        farRelay.stop()
        direct.stop()
        relay.stop()
    }

    print("path-race: the secret gone as TLS is through, with a host that does not know this device")
    do {
        let host = RaceHost(.answers(after: 0), namesProtocol: true)
        let anotherDevice = RemoteTLS.Key(identity: Data("DEVICE-2".utf8), secret: Data(repeating: 7, count: 32))
        let stranger = RaceHost(.answers(after: 0), keys: [anotherDevice], namesProtocol: true)
        // The refusal is in by the time a busy link looks.
        let wasMissing = Locked(false)
        RemoteDaemonLink.exporterSecret = { connection in
            Thread.sleep(forTimeInterval: 0.1)
            let secret = RemoteTLS.exporterSecret(of: connection)
            wasMissing.mutate { $0 = $0 || secret == nil }
            return secret
        }
        race(direct: stranger.endpoint, relay: host.endpoint)
        let (link, answer, isLost, _) = raceHello()
        check(
            waitUntil(promptly) { answer.value?.isSuccess == true } && !isLost.value,
            "the hello is answered, through the relay"
        )
        check(wasMissing.value && stranger.connectionCount == 2, "direct, its secret missing, was dialled again")
        check(RemoteDaemonLink.falseStarts, "and refused again: links go on to False Start")
        RemoteDaemonLink.exporterSecret = RemoteTLS.exporterSecret(of:)
        RemoteDaemonLink.falseStarts = true
        link.cancel()
        host.stop()
        stranger.stop()
    }

    print("path-race: the secret there as TLS is through")
    do {
        let host = RaceHost(.answers(after: 0), namesProtocol: true)
        let hop = DelayHop(to: host.endpoint, oneWay: 0.02)
        race(direct: hop.endpoint, relay: hop.endpoint)
        for _ in 0 ..< 2 {
            let (link, answer, _, _) = raceHello()
            check(waitUntil(promptly) { answer.value?.isSuccess == true }, "the hello is answered")
            link.cancel()
        }
        check(host.firstOperations == [hello, hello], "each over one connection")
        check(hop.offeredProtocol == [true, true], "and each offered to False Start")
        hop.stop()
        host.stop()
    }
}

func runPathRaceCases() {
    let hello = iGhostVTOperation.hello.rawValue
    let anotherDevice = [RemoteTLS.Key(identity: Data("DEVICE-2".utf8), secret: Data(repeating: 7, count: 32))]

    for namesProtocol in [false, true] {
        let hosts = namesProtocol ? "hosts after 1.7.0 (462)" : "hosts as 1.7.0 (462)"

        print("path-race: direct closes once TLS is through, before answering (\(hosts))")
        do {
            let host = RaceHost(.answers(after: 0), namesProtocol: namesProtocol)
            let impostor = RaceHost(.closesWhenThrough, namesProtocol: namesProtocol)
            race(direct: impostor.endpoint, relay: host.endpoint)
            let (link, answer, isLost, start) = raceHello()
            check(waitUntil(promptly) { answer.value != nil }, "the hello is answered")
            check(answer.value?.isSuccess == true, "by the host")
            if let at = answer.value?.at {
                print("        after \(milliseconds(at.timeIntervalSince(start)))")
            }
            let closedAt = impostor.read { $0.clients.first?.closedAt } ?? .distantPast
            let dialledAt = host.read { $0.clients.first?.connectedAt } ?? .distantFuture
            check(
                dialledAt.timeIntervalSince(closedAt) < 0.7,
                "through the relay once direct closed, not after its 1 s head start"
            )
            check(host.firstOperations == [hello], "over one relayed connection, the hello its first frame")
            check(!isLost.value, "and the link is up")
            check(
                !RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network),
                "with no mark against direct: its last address was not dialled"
            )
            link.cancel()
            host.stop()
            impostor.stop()
        }

        print("path-race: direct reaches a host that does not know this device (\(hosts))")
        do {
            let host = RaceHost(.answers(after: 0), namesProtocol: namesProtocol)
            let stranger = RaceHost(.answers(after: 0), keys: anotherDevice, namesProtocol: namesProtocol)
            // The refusal can take the secret away from a link that has yet
            // to look, which then dials direct once more
            // (`runSecretAtReadyCases`): here it comes once the hello, the
            // second to look, has it. Without False Start a link looks only
            // after the host's Finished, which this one never sends.
            let hop = DelayHop(to: stranger.endpoint, oneWay: 0, passing: 1)
            let looks = Locked(0)
            RemoteDaemonLink.exporterSecret = { connection in
                let secret = RemoteTLS.exporterSecret(of: connection)
                looks.mutate { $0 += 1 }
                return secret
            }
            race(direct: hop.endpoint, relay: host.endpoint)
            let (link, answer, isLost, start) = raceHello()
            check(
                waitUntil(promptly) { hop.isKeeping && (!namesProtocol || looks.value >= 2) },
                "direct is on its way to being refused"
            )
            hop.release()
            check(waitUntil(promptly) { answer.value != nil }, "the hello is answered")
            check(answer.value?.isSuccess == true, "by the host")
            if let at = answer.value?.at {
                print("        after \(milliseconds(at.timeIntervalSince(start)))")
            }
            check(stranger.connectionCount == 1, "direct was tried, once")
            check(host.firstOperations == [hello], "and the link went through the relay")
            check(!isLost.value, "and is up")
            RemoteDaemonLink.exporterSecret = RemoteTLS.exporterSecret(of:)
            link.cancel()
            hop.stop()
            host.stop()
            stranger.stop()
        }

        print("path-race: direct answers after the relay's head start ran out (\(hosts))")
        do {
            let host = RaceHost(.holdsAnswers, namesProtocol: namesProtocol)
            let relay = RaceHost(.answers(after: 0), namesProtocol: namesProtocol)
            race(direct: host.endpoint, relay: relay.endpoint)
            let (link, answer, isLost, start) = raceHello()
            check(waitUntil(moveLimit) { relay.isThrough }, "the relay is dialled, and through")
            host.answerHeld()
            check(waitUntil(promptly) { answer.value != nil }, "the hello is answered")
            check(answer.value?.isSuccess == true, "by the host")
            if let at = answer.value?.at {
                print("        after \(milliseconds(at.timeIntervalSince(start)))")
            }
            check(host.firstOperations == [hello], "directly")
            check(relay.firstOperations.allSatisfy { $0 == nil }, "and nothing is sent through the relay meanwhile")
            check(!isLost.value, "and the link is up")
            link.cancel()
            host.stop()
            relay.stop()
        }

        print("path-race: the first path through closes unanswered while the second is through (\(hosts))")
        do {
            // Direct is through TLS first and never answers; it closes
            // once the relay, dialled 1 s later and farther away, is
            // through as well.
            let host = RaceHost(.answers(after: 0), namesProtocol: namesProtocol)
            let silent = RaceHost(.silent, namesProtocol: namesProtocol)
            let farRelay = DelayHop(to: host.endpoint, oneWay: 0.2)
            race(direct: silent.endpoint, relay: farRelay.endpoint)
            let (link, answer, isLost, start) = raceHello()
            let pipelined = request(link, .ping)
            check(
                waitUntil(moveLimit) { host.isThrough && silent.firstOperations == [hello] },
                "both are through, and direct has the hello"
            )
            silent.dropConnections()
            check(
                waitUntil(moveLimit) { answer.value != nil && pipelined.value != nil },
                "the hello and the request behind it are answered"
            )
            check(answer.value?.isSuccess == true && pipelined.value?.isSuccess == true, "by the host")
            if let at = answer.value?.at {
                print("        after \(milliseconds(at.timeIntervalSince(start)))")
            }
            check(silent.firstOperations == [hello], "direct had the hello first")
            check(host.firstOperations == [hello], "the relay had it next, as its first frame")
            check(
                host.read { $0.clients.first?.operations } == [hello, iGhostVTOperation.ping.rawValue],
                "and the request after it, once each"
            )
            check(!isLost.value, "and the link is up")
            link.cancel()
            farRelay.stop()
            host.stop()
            silent.stop()
        }
    }

    print("path-race: direct is through TLS and never answers")
    do {
        let host = RaceHost(.answers(after: 0), namesProtocol: true)
        let silent = RaceHost(.silent, namesProtocol: true)
        race(direct: silent.endpoint, relay: host.endpoint)
        let (link, answer, isLost, start) = raceHello()
        check(waitUntil(2 + promptly) { answer.value != nil }, "the hello is answered")
        check(answer.value?.isSuccess == true, "by the host")
        if let at = answer.value?.at {
            print("        after \(milliseconds(at.timeIntervalSince(start)))")
            check(at.timeIntervalSince(start) >= 2, "once direct has had its time")
        }
        check(silent.firstOperations == [hello], "direct had the hello first")
        check(host.firstOperations == [hello], "then the relay, as its first frame")
        check(!isLost.value, "and the link is up")
        check(
            !RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network),
            "with no mark against direct: its last address was not dialled"
        )
        link.cancel()
        host.stop()
        silent.stop()
    }

    // With False Start, whatever sends a ServerHello is through TLS as far
    // as this end can tell, the paired device or not.
    for (name, keys) in [("the host", nil), ("another host", anotherDevice)] {
        print("path-race: direct goes silent after its ServerHello (\(name))")
        let host = SessionHost(relayDelay: 0)
        let target = RaceHost(.answers(after: 0), keys: keys, namesProtocol: true)
        let stalled = DelayHop(to: target.endpoint, oneWay: 0, passing: 1)
        race(direct: stalled.endpoint, relay: host.relayEndpoint)
        for attempt in ["a tab", "the next tab"] {
            let tab = Tab(sessionID: host.sessionID)
            let start = Date()
            tab.transport.connect(takingOver: true)
            let isConnected = waitUntil(2 + moveLimit) { tab.isConnected }
            print("        after \(milliseconds(Date().timeIntervalSince(start)))")
            check(isConnected, "\(attempt) connects, through the relay")
            tab.transport.disconnect()
        }
        check(target.firstOperations.allSatisfy { $0 == nil }, "nothing reached direct")
        stalled.stop()
        target.stop()
        host.stop()
    }

    // A connection closed with bytes still on their way delivers them
    // should its path come back: an attach among them is the last the host
    // gets, and takes the session from the connection the tab is on.
    for (hosts, namesProtocol, keepsAfterReset) in [
        ("hosts as 1.7.0 (462)", false, false),
        ("hosts after 1.7.0 (462)", true, false),
        ("hosts after 1.7.0 (462), through a proxy", true, true),
    ] {
        print("path-race: direct stalls with the attach out, and recovers once the relay has the session (\(hosts))")
        let host = SessionHost(relayDelay: 0, namesProtocol: namesProtocol)
        let stalled = DelayHop(
            to: host.directEndpoint,
            oneWay: 0,
            passing: namesProtocol ? 1 : 2,
            keepsAfterReset: keepsAfterReset,
        )
        race(direct: stalled.endpoint, relay: host.relayEndpoint)
        let tab = Tab(sessionID: host.sessionID)
        tab.transport.connect(takingOver: true)
        check(waitUntil(1.5) { stalled.isKeeping }, "direct is through, and what the tab sends on it is stuck")
        check(waitUntil(2 + moveLimit) { tab.isConnected }, "the tab connects")
        check(host.read { $0.holder?.isRelayed == true }, "through the relay")
        let attaches = { (isRelayed: Bool) in
            host.read { host in
                host.clients.filter { $0.isRelayed == isRelayed }
                    .flatMap(\.operations).count { $0 == iGhostVTOperation.attachSession.rawValue }
            }
        }
        stalled.release()
        if keepsAfterReset {
            check(waitUntil(promptly) { attaches(false) == 1 }, "the late attach takes the session")
            check(waitUntil(promptly) { attaches(true) == 2 }, "and the tab takes it back")
        } else {
            Thread.sleep(forTimeInterval: 1)
            check(attaches(false) == 0 && attaches(true) == 1, "the late attach never reaches the host")
        }
        check(host.read { $0.holder?.isRelayed == true } && tab.isConnected, "the relay has the session")
        let isPrinting = keepPrinting(host)
        tab.startTyping()
        Thread.sleep(forTimeInterval: 0.3)
        tab.stopTyping()
        isPrinting.value = false
        check(
            waitUntil(promptly) { host.read { $0.input } == tab.typed.value && !tab.typed.value.isEmpty },
            "what is typed reaches it"
        )
        check(waitUntil(promptly) { tab.shown.value == host.read { $0.output } }, "and what it prints shows, once")
        // With the late attach come and gone, whatever else takes the session
        // was asked to, though it be this device's too.
        let other = keepsAfterReset ? Tab(sessionID: host.sessionID) : nil
        if let other {
            other.transport.connect(takingOver: true)
        } else {
            host.takeElsewhere()
        }
        check(
            waitUntil(moveLimit) { if case .heldElsewhere = tab.states.value.last { true } else { false } },
            "another \(other == nil ? "device" : "window") that takes it keeps it",
        )
        Thread.sleep(forTimeInterval: 0.3)
        check(
            other.map { $0.isConnected && !$0.wasHeldElsewhere } ?? host.read { $0.holder == nil },
            "with nothing taken back"
        )
        other?.transport.disconnect()
        tab.transport.disconnect()
        stalled.stop()
        host.stop()
    }

    print("path-race: the late attach lands just ahead of the relay's")
    do {
        let host = SessionHost(relayDelay: 0, namesProtocol: true)
        let stalled = DelayHop(to: host.directEndpoint, oneWay: 0, passing: 1, keepsAfterReset: true)
        race(direct: stalled.endpoint, relay: host.relayEndpoint)
        host.land(strayAttach: stalled.release, aheadOf: .attachSession)
        let tab = Tab(sessionID: host.sessionID)
        tab.transport.connect(takingOver: false)
        check(waitUntil(2 + moveLimit) { tab.isConnected }, "the tab connects")
        check(host.read { $0.holder?.isRelayed == true }, "through the relay")
        check(!tab.wasHeldElsewhere, "and never shows the session as held elsewhere")
        tab.transport.disconnect()
        stalled.stop()
        host.stop()
    }

    // The session is taken as the host starts on the late attach, and this
    // device's once it is done: what the tab asks between is refused.
    for isDropped in [false, true] {
        print("path-race: the late attach takes the session, and the tab's next \(isDropped ? "is lost with its connection" : "comes before the host is done with it")")
        let host = SessionHost(relayDelay: 0, namesProtocol: true)
        let stalled = DelayHop(to: host.directEndpoint, oneWay: 0, passing: 1, keepsAfterReset: true)
        race(direct: stalled.endpoint, relay: host.relayEndpoint)
        let tab = Tab(sessionID: host.sessionID)
        tab.transport.connect(takingOver: true)
        check(waitUntil(2 + moveLimit) { tab.isConnected }, "the tab connects")
        host.fail(nextRelayedAttach: isDropped ? .dropped : .refused)
        stalled.release()
        if isDropped {
            check(
                waitUntil(promptly) { if case .interrupted = tab.states.value.last { true } else { false } },
                "the tab shows its connection lost, and so reconnects",
            )
        } else {
            check(
                waitUntil(promptly) { host.read { $0.refusedAttachCount == 1 && $0.holder?.isRelayed == true } }
                    && tab.isConnected,
                "the tab asks once more, and has the session back"
            )
            check(!tab.wasHeldElsewhere, "and never shows it as held elsewhere")
        }
        tab.transport.disconnect()
        stalled.stop()
        host.stop()
    }

    // The move's list request, and its attach: each with the late attach
    // just ahead of it.
    for operation in [iGhostVTOperation.listSessions, .attachSession] {
        print("path-race: the late attach lands as the tab moves to direct, ahead of its \(operation == .listSessions ? "list request" : "attach")")
        // Far enough away for the session to print between the two.
        let host = SessionHost(relayDelay: 0.05, namesProtocol: true)
        let stalled = DelayHop(to: host.directEndpoint, oneWay: 0, passing: 1, keepsAfterReset: true)
        race(direct: stalled.endpoint, relay: host.relayEndpoint)
        let tab = Tab(sessionID: host.sessionID)
        tab.transport.connect(takingOver: true)
        check(waitUntil(2 + moveLimit) { tab.isConnected }, "the tab connects")
        check(host.read { $0.holder?.isRelayed == true }, "through the relay")
        let isLanded = Locked(false)
        host.land(strayAttach: { isLanded.value = true; stalled.release() }, aheadOf: operation)
        let isPrinting = keepPrinting(host)
        // All along: what is typed during the move waits for its end.
        tab.startTyping()
        LoopbackHost.endpoint = host.directEndpoint
        NotificationCenter.default.post(
            name: RemoteHostDirectory.hostsResolved,
            object: nil,
            userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
        )
        check(waitUntil(moveLimit) { isLanded.value }, "the tab moves, and the late attach lands")
        check(
            waitUntil(promptly) {
                host.read {
                    $0.holder?.operations.contains(iGhostVTOperation.hello.rawValue) == true
                        && $0.holder !== $0.clients.first { !$0.isRelayed }
                }
            },
            "the tab has the session back",
        )
        Thread.sleep(forTimeInterval: 0.3)
        tab.stopTyping()
        isPrinting.value = false
        check(
            waitUntil(promptly) { host.read { $0.input } == tab.typed.value && !tab.typed.value.isEmpty },
            "what is typed reaches it"
        )
        check(waitUntil(promptly) { tab.shown.value == host.read { $0.output } }, "and what it prints shows, once")
        check(tab.isConnected && !tab.wasHeldElsewhere, "and the tab never shows it as held elsewhere")
        tab.transport.disconnect()
        stalled.stop()
        host.stop()
    }

    print("path-race: direct answers only once the relay has been asked too")
    do {
        let direct = RaceHost(.holdsAnswers, namesProtocol: true)
        let relay = RaceHost(.silent, namesProtocol: true)
        race(direct: direct.endpoint, relay: relay.endpoint)
        let (link, answer, isLost, start) = raceHello()
        let behind = request(link, .ping)
        check(
            waitUntil(2 + moveLimit) { relay.firstOperations == [hello] },
            "the relay is asked, direct having had its time"
        )
        check(Date().timeIntervalSince(start) >= 2, "and not before")
        direct.answerHeld()
        check(
            waitUntil(promptly) { answer.value != nil && behind.value != nil },
            "the hello and the request behind it are answered"
        )
        check(
            waitUntil(promptly) { relay.read { $0.clients.allSatisfy(\.isClosed) } },
            "the relay is closed, as direct answered first"
        )
        check(relay.read { $0.clients.map(\.operations) } == [[hello]], "having had the hello alone")
        check(direct.read { $0.clients.allSatisfy { !$0.isClosed } } && !isLost.value, "and the link is up over direct")
        check(
            !RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network),
            "which does not count as failed"
        )
        link.cancel()
        direct.stop()
        relay.stop()
    }

    print("path-race: direct never answers, and the owner reads nothing as its time runs out")
    do {
        let direct = RaceHost(.silent, namesProtocol: true)
        let relay = RaceHost(.answers(after: 0), namesProtocol: true)
        race(direct: direct.endpoint, relay: relay.endpoint)
        let (link, answer, _, _) = raceHello()
        link.setReceivingPaused(true)
        check(waitUntil(1 + moveLimit) { direct.isThrough && relay.isThrough }, "both are through")
        Thread.sleep(forTimeInterval: 2.5)
        check(relay.firstOperations == [nil], "the relay is not asked while nothing is read")
        link.setReceivingPaused(false)
        check(waitUntil(2 + moveLimit) { answer.value?.isSuccess == true }, "it is once reading resumes, and answers")
        link.cancel()
        direct.stop()
        relay.stop()
    }

    print("path-race: the owner reads nothing for longer than direct has before the relay is asked too")
    do {
        let direct = RaceHost(.answers(after: 0), namesProtocol: true)
        let relay = RaceHost(.answers(after: 0), namesProtocol: true)
        race(direct: direct.endpoint, relay: relay.endpoint)
        let (link, answer, isLost, _) = raceHello()
        link.setReceivingPaused(true)
        check(waitUntil(moveLimit) { relay.isThrough }, "both are through")
        Thread.sleep(forTimeInterval: 2.5)
        check(
            answer.value == nil && relay.firstOperations == [nil],
            "the relay is not asked: direct may have answered long ago"
        )
        link.setReceivingPaused(false)
        check(waitUntil(promptly) { answer.value?.isSuccess == true }, "as it had")
        check(
            !isLost.value && !RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network),
            "and does not count as failed"
        )
        link.cancel()
        direct.stop()
        relay.stop()
    }

    print("path-race: direct answers late, and the relay never gets through")
    do {
        // Well past the 2 s a path that is through would have left it.
        let host = RaceHost(.answers(after: 3), namesProtocol: true)
        let nowhere = SilentListener()
        race(direct: host.endpoint, relay: nowhere.endpoint)
        let (link, answer, isLost, _) = raceHello()
        check(waitUntil(3 + promptly) { answer.value != nil }, "the hello is answered")
        check(
            answer.value?.isSuccess == true && host.firstOperations == [hello],
            "directly: a path that is not through takes nothing over"
        )
        check(!isLost.value, "and the link is up")
        link.cancel()
        host.stop()
        nowhere.stop()
    }

    print("path-race: the only path is through and never answers")
    do {
        let limit = RemoteDaemonLink.candidateAnswerLimit
        RemoteDaemonLink.candidateAnswerLimit = 3
        let silent = RaceHost(.silent, namesProtocol: true)
        race(direct: silent.endpoint, relay: silent.endpoint)
        RelayConfigurationStore.current = nil
        let (link, answer, isLost, start) = raceHello()
        check(waitUntil(3 + promptly) { isLost.value }, "the link is lost")
        check(Date().timeIntervalSince(start) >= 2.9, "once it has had the longer time an only path has")
        check(answer.value?.isSuccess == false, "and the hello answered as failed")
        check(
            !RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network),
            "with no mark against direct: no other path did better"
        )
        link.cancel()
        silent.stop()
        RemoteDaemonLink.candidateAnswerLimit = limit
    }

    for (name, isSatisfied, answersAfter, isKept) in [
        ("goes away", false, nil, false),
        ("changes, and the host never answers", true, nil, false),
        ("changes, and the host answers", true, 2, true),
    ] as [(String, Bool, TimeInterval?, Bool)] {
        print("path-race: the network \(name), the hello on its way")
        let host = RaceHost(answersAfter.map { .answers(after: $0) } ?? .silent, namesProtocol: true)
        race(direct: host.endpoint, relay: host.endpoint)
        RelayConfigurationStore.current = nil
        let (link, answer, isLost, _) = raceHello()
        check(waitUntil(promptly) { host.firstOperations == [hello] }, "the host has the hello")
        let changed = networkChanged(isSatisfied: isSatisfied)
        let limit = isSatisfied ? RemoteAccess.pathChangeReplyLimit : 0
        if isKept {
            Thread.sleep(forTimeInterval: limit + 0.5)
            check(answer.value?.isSuccess == true && !isLost.value, "the link is kept")
        } else {
            check(waitUntil(limit + promptly) { isLost.value }, "the link is given up, as one in use is")
            let after = Date().timeIntervalSince(changed)
            print("        after \(milliseconds(after))")
            if isSatisfied {
                check(after >= limit - 0.1, "once the host has had its time")
            }
        }
        link.cancel()
        host.stop()
    }

    let ping = iGhostVTOperation.ping.rawValue

    runSecretAtReadyCases()

    print("path-race: sending the hello closes the first path through")
    do {
        let host = RaceHost(.answers(after: 0), namesProtocol: true)
        let direct = RaceHost(.answers(after: 0), namesProtocol: true)
        race(direct: direct.endpoint, relay: host.endpoint)
        // Asked as TLS is through, then for the hello.
        let asked = Locked(0)
        RemoteDaemonLink.exporterSecret = { connection in
            asked.mutate { $0 += 1 }
            return asked.value == 2 ? nil : RemoteTLS.exporterSecret(of: connection)
        }
        let (link, answer, isLost, _) = raceHello()
        let behind = [request(link, .ping), request(link, .ping)]
        check(
            waitUntil(promptly) { answer.value != nil && behind.allSatisfy { $0.value != nil } },
            "the hello and the requests behind it are answered"
        )
        check(answer.value?.isSuccess == true && behind.allSatisfy { $0.value?.isSuccess == true }, "by the host")
        check(direct.firstOperations.compactMap { $0 }.isEmpty, "direct saw none of them")
        check(
            host.read { $0.clients.first?.operations } == [hello, ping, ping],
            "the relay had them in order, the hello first"
        )
        check(!isLost.value, "and the link is up")
        check(
            !RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network),
            "with no mark against direct"
        )
        link.cancel()
        RemoteDaemonLink.exporterSecret = RemoteTLS.exporterSecret(of:)
        host.stop()
        direct.stop()
    }

    print("path-race: a request sent while the first path through has not answered")
    do {
        let host = RaceHost(.answers(after: 0), namesProtocol: true)
        let silent = RaceHost(.silent, namesProtocol: true)
        race(direct: silent.endpoint, relay: host.endpoint)
        let (link, answer, isLost, _) = raceHello()
        check(waitUntil(promptly) { silent.firstOperations == [hello] }, "direct has the hello")
        let late = request(link, .ping)
        check(
            waitUntil(1.5) { silent.read { $0.clients.first?.operations } == [hello, ping] },
            "the request goes out on direct at once"
        )
        silent.dropConnections()
        check(waitUntil(promptly) { answer.value != nil && late.value != nil }, "both are answered")
        check(host.read { $0.clients.first?.operations } == [hello, ping], "and both again on the relay, in order")
        check(!isLost.value, "and the link is up")
        link.cancel()
        host.stop()
        silent.stop()
    }

    print("path-race: cancelled while the first path through has not answered")
    do {
        let host = RaceHost(.answers(after: 0), namesProtocol: true)
        let silent = RaceHost(.silent, namesProtocol: true)
        race(direct: silent.endpoint, relay: host.endpoint)
        let (link, answer, isLost, _) = raceHello()
        check(waitUntil(promptly) { silent.firstOperations == [hello] }, "direct has the hello")
        link.cancel()
        check(waitUntil(promptly) { answer.value?.isSuccess == false }, "the hello is answered as failed")
        check(waitUntil(promptly) { silent.read { $0.clients.allSatisfy(\.isClosed) } }, "the connection closes")
        // Past the relay's head start.
        Thread.sleep(forTimeInterval: 1.2)
        check(
            host.read { $0.clients.allSatisfy { $0.isClosed && $0.operations.isEmpty } },
            "nothing goes through the relay"
        )
        check(!isLost.value, "and nothing is reported lost")
        host.stop()
        silent.stop()
    }

    print("path-race: the network changes with both paths through, and neither answers")
    do {
        let direct = RaceHost(.silent, namesProtocol: true)
        let relay = RaceHost(.silent, namesProtocol: true)
        race(direct: direct.endpoint, relay: relay.endpoint)
        let (link, _, isLost, _) = raceHello()
        check(waitUntil(moveLimit) { relay.isThrough }, "both are through")
        let changed = networkChanged()
        check(
            waitUntil(RemoteAccess.pathChangeReplyLimit + promptly) { isLost.value },
            "the link is given up, not after a path's whole time each"
        )
        let after = Date().timeIntervalSince(changed)
        print("        after \(milliseconds(after))")
        check(after >= RemoteAccess.pathChangeReplyLimit - 0.1, "once they have had their time")
        check(relay.firstOperations == [hello], "the relay was asked meanwhile")
        check(
            !RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network),
            "with no mark against direct: the network is another now"
        )
        link.cancel()
        direct.stop()
        relay.stop()
    }

    for namesProtocol in [false, true] {
        print("path-race: the network changes, and the host is alive but long with the hello (\(namesProtocol ? "hosts after 1.7.0 (462)" : "hosts as 1.7.0 (462)"))")
        let direct = RaceHost(.holdsAllButPings, namesProtocol: namesProtocol)
        let relay = RaceHost(.holdsAllButPings, namesProtocol: namesProtocol)
        race(direct: direct.endpoint, relay: relay.endpoint)
        let (link, answer, isLost, _) = raceHello()
        check(waitUntil(moveLimit) { direct.firstOperations == [hello] }, "the host has the hello")
        _ = networkChanged()
        check(!waitUntil(RemoteAccess.pathChangeReplyLimit + 1) { isLost.value }, "the link is kept")
        direct.answerHeld()
        relay.answerHeld()
        check(waitUntil(promptly) { answer.value?.isSuccess == true }, "and the hello answered")
        link.cancel()
        direct.stop()
        relay.stop()
    }

    print("path-race: the network changes with direct silent and the relay still connecting")
    do {
        let direct = RaceHost(.silent, namesProtocol: true)
        let nowhere = SilentListener()
        race(direct: direct.endpoint, relay: nowhere.endpoint)
        let (link, _, isLost, _) = raceHello()
        check(waitUntil(moveLimit) { nowhere.count == 1 }, "the relay is dialled")
        let changed = networkChanged()
        check(
            waitUntil(RemoteAccess.pathChangeReplyLimit + promptly) { isLost.value },
            "the link is given up: both were dialled over the network before"
        )
        print("        after \(milliseconds(Date().timeIntervalSince(changed)))")
        link.cancel()
        direct.stop()
        nowhere.stop()
    }

    // The relay is dialled over the network there is now, but direct, which
    // may work there as well, only by the next link.
    for relayAnswers in [false, true] {
        print("path-race: the network changes with direct silent, before the relay is dialled; the relay \(relayAnswers ? "answers" : "is silent too")")
        var direct: RaceHost!, relay: RaceHost!, link: RemoteDaemonLink!
        var answer: Locked<(at: Date, isSuccess: Bool)?>!, isLost: Locked<Bool>!, changed: Date!
        // Again if direct takes as long to get through as the relay waits.
        for _ in 0 ..< 5 {
            direct = RaceHost(.silent, namesProtocol: true)
            relay = RaceHost(relayAnswers ? .answers(after: 0) : .silent, namesProtocol: true)
            race(direct: direct.endpoint, relay: relay.endpoint)
            (link, answer, isLost, _) = raceHello()
            // Through at the host is not yet through at the link, which hears
            // of no change before it is.
            _ = waitUntil(moveLimit) { direct.firstOperations == [hello] }
            changed = networkChanged()
            guard !relay.firstOperations.isEmpty else { break }
            link.cancel()
            direct.stop()
            relay.stop()
        }
        check(relay.firstOperations.isEmpty, "the relay is not dialled yet")
        if relayAnswers {
            check(waitUntil(2 + moveLimit) { answer.value?.isSuccess == true }, "the relay answers")
            check(!waitUntil(RemoteAccess.pathChangeReplyLimit) { isLost.value }, "and the link stays up")
        } else {
            check(
                waitUntil(RemoteAccess.pathChangeReplyLimit + promptly) { isLost.value },
                "the link is given up as one that had chosen direct"
            )
            print("        after \(milliseconds(Date().timeIntervalSince(changed)))")
            check(relay.firstOperations == [hello], "the relay was asked meanwhile")
            check(
                !RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network),
                "with no mark against direct"
            )
        }
        link.cancel()
        direct.stop()
        relay.stop()
    }

    // A replacement is chosen as soon as TLS is ready, so it must not False
    // Start: TLS would say ready before the host had shown it holds the key.
    print("path-race: what a link and its replacement offer the host in TLS")
    do {
        RelayConfigurationStore.current = nil
        let host = Host()
        let hop = DelayHop(to: LoopbackHost.endpoint!, oneWay: 0)
        LoopbackHost.endpoint = hop.endpoint
        let owned = own(dialsReplacement: true)
        host.read { $0.clients[0].answer = .never }
        _ = networkChanged()
        check(waitUntil(8) { host.read { $0.clients.count == 2 && $0.clients[1].isReady } }, "a replacement is through")
        check(hop.offeredProtocol == [true, false], "the link offers to False Start, its replacement does not")
        owned.link.cancel()
        hop.stop()
        host.stop()
    }

    LoopbackHost.endpoint = nil
    RelayConfigurationStore.current = nil
}

extension RaceHost {
    func read<T>(_ body: (RaceHost) -> T) -> T {
        queue.sync { body(self) }
    }
}
