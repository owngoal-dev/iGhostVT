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
        /// Closes the connection once TLS is through, before reading.
        case closesWhenThrough
        /// Reads, answers nothing, and closes after `closeAfter`.
        case silent(closeAfter: TimeInterval)
    }

    final class Client {
        let frames: RemoteFrameConnection
        var operations: [UInt64] = []
        var isReady = false
        var isClosed = false

        init(frames: RemoteFrameConnection) {
            self.frames = frames
        }
    }

    let queue = DispatchQueue(label: "link-switch.race-host")
    private let behavior: Behavior
    private let listener: NWListener
    private(set) var endpoint: NWEndpoint!
    /// Confined to `queue`.
    private(set) var clients: [Client] = []

    /// `keys` defaults to the paired device's; `namesProtocol` makes it a
    /// listener from after 1.7.0 (462), which lets a client False Start.
    init(_ behavior: Behavior, keys: [RemoteTLS.Key]? = nil, namesProtocol: Bool) {
        self.behavior = behavior
        let keys = keys ?? [RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey)]
        let parameters = namesProtocol ? RemoteTLS.listenerParameters(keys: keys) : RemoteTLS.parameters(keys: keys)
        listener = try! NWListener(using: parameters, on: .any)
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
        frames.onClosed = { _ in client.isClosed = true }
        frames.onReady = { [behavior, queue] in
            client.isReady = true
            switch behavior {
            case .closesWhenThrough:
                frames.close(reason: "not answering")
            case let .silent(closeAfter):
                queue.asyncAfter(deadline: .now() + closeAfter) { frames.close(reason: "not answering") }
            case .answers:
                break
            }
        }
        frames.onFrame = { [behavior, queue] header, object in
            client.operations.append(xpc_dictionary_get_uint64(object, iGhostVTWireKey.operation))
            guard case let .answers(delay) = behavior, header.tag != 0 else { return }
            let reply = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.version, iGhostVTProtocol.version)
            xpc_dictionary_set_int64(reply, iGhostVTWireKey.code, iGhostVTReplyCode.success.rawValue)
            queue.asyncAfter(deadline: .now() + delay) {
                frames.send(.reply, tag: header.tag, object: reply)
            }
        }
        frames.start()
    }

    var connectionCount: Int {
        queue.sync { clients.count }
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
/// TLS takes the time a far one would.
final class DelayHop: @unchecked Sendable {
    private let queue = DispatchQueue(label: "link-switch.delay-hop")
    private let target: NWEndpoint
    private let oneWay: TimeInterval
    private let listener: NWListener
    private var connections: [NWConnection] = []
    /// The first bytes of each connection from the client, its ClientHello,
    /// in the order they came.
    private var firstBytes: [Data] = []
    private(set) var endpoint: NWEndpoint!

    init(to target: NWEndpoint, oneWay: TimeInterval) {
        self.target = target
        self.oneWay = oneWay
        listener = try! NWListener(using: .tcp, on: .any)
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
        pump(client, to: upstream, isFirst: true)
        pump(upstream, to: client)
    }

    /// Whether each connection offered `RemoteTLS.applicationProtocol`,
    /// which a ClientHello names in the clear.
    var offeredProtocol: [Bool] {
        queue.sync { firstBytes.map { $0.range(of: Data(RemoteTLS.applicationProtocol.utf8)) != nil } }
    }

    private func pump(_ from: NWConnection, to: NWConnection, isFirst: Bool = false) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            let delay = DispatchTime.now() + oneWay
            if let data, !data.isEmpty {
                if isFirst {
                    firstBytes.append(data)
                }
                queue.asyncAfter(deadline: delay) {
                    to.send(content: data, completion: .contentProcessed { _ in })
                }
            }
            if isComplete || error != nil {
                queue.asyncAfter(deadline: delay) { to.cancel() }
                return
            }
            pump(from, to: to)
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
func raceHello() -> (link: RemoteDaemonLink, answer: Locked<(at: Date, isSuccess: Bool)?>, isLost: Locked<Bool>, start: Date) {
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
            check(waitUntil(3) { answer.value != nil }, "the hello is answered")
            check(answer.value?.isSuccess == true, "by the host")
            if let at = answer.value?.at {
                print("        after \(milliseconds(at.timeIntervalSince(start)))")
                check(at.timeIntervalSince(start) < 0.9, "through the relay at once, not after its 1 s head start")
            }
            check(host.firstOperations == [hello], "over one relayed connection, the hello its first frame")
            check(!isLost.value, "and the link is up")
            check(RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network), "direct counts as failed")
            link.cancel()
            host.stop()
            impostor.stop()
        }

        print("path-race: direct reaches a host that does not know this device (\(hosts))")
        do {
            let host = RaceHost(.answers(after: 0), namesProtocol: namesProtocol)
            let stranger = RaceHost(.answers(after: 0), keys: anotherDevice, namesProtocol: namesProtocol)
            race(direct: stranger.endpoint, relay: host.endpoint)
            let (link, answer, isLost, start) = raceHello()
            check(waitUntil(3) { answer.value != nil }, "the hello is answered")
            check(answer.value?.isSuccess == true, "by the host")
            if let at = answer.value?.at {
                print("        after \(milliseconds(at.timeIntervalSince(start)))")
            }
            check(stranger.connectionCount == 1, "direct was tried")
            check(host.firstOperations == [hello], "and the link went through the relay")
            check(!isLost.value, "and is up")
            link.cancel()
            host.stop()
            stranger.stop()
        }

        print("path-race: direct answers after the relay's head start ran out (\(hosts))")
        do {
            let host = RaceHost(.answers(after: 1.5), namesProtocol: namesProtocol)
            let relay = RaceHost(.answers(after: 0), namesProtocol: namesProtocol)
            race(direct: host.endpoint, relay: relay.endpoint)
            let (link, answer, isLost, start) = raceHello()
            check(waitUntil(3) { answer.value != nil }, "the hello is answered")
            check(answer.value?.isSuccess == true, "by the host")
            if let at = answer.value?.at {
                print("        after \(milliseconds(at.timeIntervalSince(start)))")
            }
            check(host.firstOperations == [hello], "directly")
            check(relay.connectionCount == 0, "and the relay is never dialled while direct may answer")
            check(!isLost.value, "and the link is up")
            link.cancel()
            host.stop()
            relay.stop()
        }

        print("path-race: the first path through closes unanswered while the second is through (\(hosts))")
        do {
            // Direct is through TLS first and never answers; the relay,
            // dialled at 1 s, is through while direct still waits.
            let host = RaceHost(.answers(after: 0), namesProtocol: namesProtocol)
            let silent = RaceHost(.silent(closeAfter: 1.5), namesProtocol: namesProtocol)
            let farDirect = DelayHop(to: silent.endpoint, oneWay: 0.6)
            let farRelay = DelayHop(to: host.endpoint, oneWay: 0.4)
            race(direct: farDirect.endpoint, relay: farRelay.endpoint)
            let (link, answer, isLost, start) = raceHello()
            let pipelined = request(link, .ping)
            check(waitUntil(7) { answer.value != nil && pipelined.value != nil }, "the hello and the request behind it are answered")
            check(answer.value?.isSuccess == true && pipelined.value?.isSuccess == true, "by the host")
            if let at = answer.value?.at {
                print("        after \(milliseconds(at.timeIntervalSince(start)))")
            }
            check(silent.firstOperations == [hello], "direct had the hello first")
            check(host.firstOperations == [hello], "the relay had it next, as its first frame")
            check(host.read { $0.clients.first?.operations } == [hello, iGhostVTOperation.ping.rawValue], "and the request after it, once each")
            check(!isLost.value, "and the link is up")
            link.cancel()
            farDirect.stop()
            farRelay.stop()
            host.stop()
            silent.stop()
        }
    }

    print("path-race: direct is through TLS and never answers")
    do {
        let limit = RemoteDaemonLink.leaderAnswerLimit
        RemoteDaemonLink.leaderAnswerLimit = 2
        let host = RaceHost(.answers(after: 0), namesProtocol: true)
        let silent = RaceHost(.silent(closeAfter: 60), namesProtocol: true)
        race(direct: silent.endpoint, relay: host.endpoint)
        let (link, answer, isLost, start) = raceHello()
        check(waitUntil(5) { answer.value != nil }, "the hello is answered")
        check(answer.value?.isSuccess == true, "by the host")
        if let at = answer.value?.at {
            print("        after \(milliseconds(at.timeIntervalSince(start)))")
            check(at.timeIntervalSince(start) >= 2, "once direct has had its time")
        }
        check(silent.firstOperations == [hello], "direct had the hello first")
        check(host.firstOperations == [hello], "then the relay, as its first frame")
        check(!isLost.value, "and the link is up")
        link.cancel()
        host.stop()
        silent.stop()
        RemoteDaemonLink.leaderAnswerLimit = limit
    }

    let ping = iGhostVTOperation.ping.rawValue

    print("path-race: sending the hello closes the first path through")
    do {
        let host = RaceHost(.answers(after: 0), namesProtocol: true)
        let direct = RaceHost(.answers(after: 0), namesProtocol: true)
        race(direct: direct.endpoint, relay: host.endpoint)
        let hasFailed = Locked(false)
        RemoteDaemonLink.exporterSecret = { connection in
            guard hasFailed.value else {
                hasFailed.value = true
                return nil
            }
            return RemoteTLS.exporterSecret(of: connection)
        }
        let (link, answer, isLost, _) = raceHello()
        let behind = [request(link, .ping), request(link, .ping)]
        check(waitUntil(3) { answer.value != nil && behind.allSatisfy { $0.value != nil } }, "the hello and the requests behind it are answered")
        check(answer.value?.isSuccess == true && behind.allSatisfy { $0.value?.isSuccess == true }, "by the host")
        check(direct.firstOperations.compactMap { $0 }.isEmpty, "direct saw none of them")
        check(host.read { $0.clients.first?.operations } == [hello, ping, ping], "the relay had them in order, the hello first")
        check(!isLost.value, "and the link is up")
        link.cancel()
        RemoteDaemonLink.exporterSecret = RemoteTLS.exporterSecret(of:)
        host.stop()
        direct.stop()
    }

    print("path-race: a request sent while the first path through has not answered")
    do {
        let host = RaceHost(.answers(after: 0), namesProtocol: true)
        let silent = RaceHost(.silent(closeAfter: 0.6), namesProtocol: true)
        race(direct: silent.endpoint, relay: host.endpoint)
        let (link, answer, isLost, _) = raceHello()
        check(waitUntil(0.5) { silent.firstOperations == [hello] }, "direct has the hello")
        let late = request(link, .ping)
        check(waitUntil(3) { answer.value != nil && late.value != nil }, "both are answered")
        check(silent.read { $0.clients.first?.operations } == [hello, ping], "the request went out on direct at once")
        check(host.read { $0.clients.first?.operations } == [hello, ping], "and both again on the relay, in order")
        check(!isLost.value, "and the link is up")
        link.cancel()
        host.stop()
        silent.stop()
    }

    print("path-race: cancelled while the first path through has not answered")
    do {
        let host = RaceHost(.answers(after: 0), namesProtocol: true)
        let silent = RaceHost(.silent(closeAfter: 60), namesProtocol: true)
        race(direct: silent.endpoint, relay: host.endpoint)
        let (link, answer, isLost, _) = raceHello()
        check(waitUntil(0.5) { silent.firstOperations == [hello] }, "direct has the hello")
        link.cancel()
        check(waitUntil(1) { answer.value?.isSuccess == false }, "the hello is answered as failed")
        check(waitUntil(1) { silent.read { $0.clients.allSatisfy(\.isClosed) } }, "the connection closes")
        Thread.sleep(forTimeInterval: 1.2)
        check(host.connectionCount == 0 && !isLost.value, "the relay is never dialled, and nothing is reported lost")
        host.stop()
        silent.stop()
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
