import CryptoKit
import Dispatch
import Foundation
import Network
import XPC

/// A host with one shell session, answering a tab as `ighostvtd-remote` and
/// the daemon behind it do — hello, attach from an output offset (resending
/// only what the tab missed, within the last `continuationWindow` bytes),
/// write, resize, ping, list — reached two ways: through a "relay" whose
/// frames take `relayDelay` each way, and direct. As on the real host,
/// attaching the session over another connection takes it from the one that
/// had it (`sessionTaken`), whose writes are refused from then; the remote
/// helper answers a ping itself, while everything else waits its turn in the
/// queue to the daemon (`relayDaemonLag` for a relayed connection).
final class SessionHost: @unchecked Sendable {
    /// How the direct connection lets the tab down, if it does.
    enum DirectFailure {
        case none
        /// Never answering the attach, should that be sooner.
        case closesWhenThrough
        case closesOnAttach
        /// Until `answerAttach()`, if that ever comes.
        case holdsAttach
    }

    final class Client {
        let frames: RemoteFrameConnection
        let isRelayed: Bool
        let lane: DispatchQueue
        let daemonLane: DispatchQueue
        let connectedAt = Date()
        var isClosed = false
        var operations: [UInt64] = []
        /// Its hello said it is a spare (`iGhostVTWireKey.spare`).
        var isSpare = false

        init(frames: RemoteFrameConnection, isRelayed: Bool) {
            self.frames = frames
            self.isRelayed = isRelayed
            lane = DispatchQueue(label: "link-switch.session-host.lane")
            daemonLane = DispatchQueue(label: "link-switch.session-host.daemon")
        }
    }

    let sessionID: UInt64 = 7
    let relayDelay: TimeInterval
    let relayDaemonLag: TimeInterval
    let continuationWindow: Int
    let directFailure: DirectFailure
    /// A listener from after 1.7.0 (462), which lets a client False Start.
    private let namesProtocol: Bool
    /// Its hello answers say it takes spares, as a host after 1.7.0 (462).
    /// On `queue`.
    var takesSpares = false
    /// Spares whose frames it reads and never answers, as a connection that
    /// died unnoticed. On `queue`.
    var ignoresSpares = false
    private(set) var ignoredOperations: [UInt64] = []
    /// Run once, when a relayed connection's list request has been answered.
    var onRelayedList: (() -> Void)?
    private(set) var foreground = "zsh"
    /// Confined to `queue`, as is everything below.
    let queue = DispatchQueue(label: "link-switch.session-host")
    private(set) var clients: [Client] = []
    private(set) var holder: Client?
    /// Another device has the session: only a takeover gets it back.
    private var isElsewhere = false
    /// What waits for the tab's late attach to land first (`land`).
    private var strayAttach: (release: () -> Void, operation: iGhostVTOperation)?
    private var behindStrayAttach: (() -> Void)?
    private var isStrayAttachUnnoted = false
    enum AttachFailure {
        case refused
        case dropped
    }

    private var nextRelayedAttachFailure: AttachFailure?
    private(set) var refusedAttachCount = 0
    /// Everything the session printed, and every byte written to it.
    private(set) var output = Data("$ ".utf8)
    private(set) var input = Data()
    private(set) var refusedWrites = 0
    /// When the session was last attached, and over which client.
    private(set) var attachedAt: Date?
    private var heldAttach: (() -> Void)?
    private var listeners: [NWListener] = []
    private(set) var relayEndpoint: NWEndpoint!
    private(set) var directEndpoint: NWEndpoint!

    init(
        relayDelay: TimeInterval,
        relayDaemonLag: TimeInterval = 0,
        continuationWindow: Int = 256 * 1024,
        directFailure: DirectFailure = .none,
        namesProtocol: Bool = false,
    ) {
        self.namesProtocol = namesProtocol
        self.relayDelay = relayDelay
        self.relayDaemonLag = relayDaemonLag
        self.continuationWindow = continuationWindow
        self.directFailure = directFailure
        relayEndpoint = listen(isRelayed: true)
        directEndpoint = listen(isRelayed: false)
    }

    private func listen(isRelayed: Bool) -> NWEndpoint {
        let keys = [RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey)]
        let parameters = namesProtocol ? RemoteTLS.listenerParameters(keys: keys) : RemoteTLS.parameters(keys: keys)
        let listener = try! NWListener(using: parameters, on: ListenerPort.free())
        let isListening = Locked(false)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection, isRelayed: isRelayed)
        }
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                isListening.value = true
            }
        }
        listener.start(queue: queue)
        _ = waitUntil(5) { isListening.value }
        queue.sync { listeners.append(listener) }
        return .hostPort(host: "127.0.0.1", port: listener.port!)
    }

    private func accept(_ connection: NWConnection, isRelayed: Bool) {
        let frames = RemoteFrameConnection(connection: connection, queue: queue)
        let client = Client(frames: frames, isRelayed: isRelayed)
        clients.append(client)
        frames.onClosed = { _ in client.isClosed = true }
        if !isRelayed, directFailure == .closesWhenThrough {
            frames.onReady = { [queue] in
                queue.asyncAfter(deadline: .now() + 0.01) { frames.close(reason: "dropped") }
            }
        }
        // Weakly throughout: a case's host goes while its delay lines may
        // still hold frames.
        frames.onFrame = { [weak self] header, object in
            guard let self else { return }
            guard client.isRelayed else {
                read(header, object, from: client)
                return
            }
            // In order, each `relayDelay` after it arrived.
            let due = Date().addingTimeInterval(relayDelay)
            client.lane.async { [weak self, queue] in
                Thread.sleep(until: due)
                queue.async { self?.read(header, object, from: client) }
            }
        }
        frames.start()
    }

    /// As the remote helper reads a frame: a ping is answered at once,
    /// anything else queues for the daemon.
    private func read(_ header: IOWire.Header, _ object: xpc_object_t, from client: Client) {
        let operation = xpc_dictionary_get_uint64(object, iGhostVTWireKey.operation)
        if ignoresSpares, client.isSpare {
            ignoredOperations.append(operation)
            return
        }
        if !client.isRelayed, operation == iGhostVTOperation.attachSession.rawValue {
            switch directFailure {
            case .closesOnAttach:
                client.frames.close(reason: "dropped")
                return
            case .holdsAttach:
                let box = XPCBox(object)
                heldAttach = { [weak self] in self?.handle(header, box.object, from: client) }
                return
            case .closesWhenThrough:
                return
            case .none:
                break
            }
        }
        guard client.isRelayed, relayDaemonLag > 0, operation != iGhostVTOperation.ping.rawValue else {
            handle(header, object, from: client)
            return
        }
        let due = Date().addingTimeInterval(relayDaemonLag)
        let box = XPCBox(object)
        client.daemonLane.async { [weak self, queue] in
            Thread.sleep(until: due)
            queue.async { self?.handle(header, box.object, from: client) }
        }
    }

    private func handle(_ header: IOWire.Header, _ object: xpc_object_t, from client: Client) {
        let operation = xpc_dictionary_get_uint64(object, iGhostVTWireKey.operation)
        let isStray = client === clients.first { !$0.isRelayed }
        if !isStray, let strayAttach, strayAttach.operation.rawValue == operation {
            self.strayAttach = nil
            isStrayAttachUnnoted = strayAttach.operation == .attachSession
            let box = XPCBox(object)
            behindStrayAttach = { [weak self] in self?.handle(header, box.object, from: client) }
            strayAttach.release()
            return
        }
        defer {
            if isStray, operation == iGhostVTOperation.attachSession.rawValue, let behindStrayAttach {
                self.behindStrayAttach = nil
                behindStrayAttach()
            }
        }
        client.operations.append(operation)
        let reply = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(reply, iGhostVTWireKey.version, iGhostVTProtocol.version)
        var code = iGhostVTReplyCode.success
        switch iGhostVTOperation(rawValue: operation) {
        case .hello:
            client.isSpare = xpc_dictionary_get_bool(object, iGhostVTWireKey.spare)
            if takesSpares {
                xpc_dictionary_set_bool(reply, iGhostVTWireKey.spare, true)
            }
        case .attachSession:
            client.isSpare = false
            guard xpc_dictionary_get_uint64(object, iGhostVTWireKey.sessionID) == sessionID else {
                code = .unknownSession
                break
            }
            if client.isRelayed, let failure = nextRelayedAttachFailure {
                nextRelayedAttachFailure = nil
                guard failure == .refused else {
                    client.frames.close(reason: "dropped")
                    return
                }
                refusedAttachCount += 1
                code = .sessionBusy
                break
            }
            let isRefused = isElsewhere || (isStrayAttachUnnoted && !isStray)
            guard !isRefused || xpc_dictionary_get_bool(object, iGhostVTWireKey.takeover) else {
                isStrayAttachUnnoted = false
                code = .sessionBusy
                break
            }
            isElsewhere = false
            if let previous = holder, previous !== client {
                send(event(.sessionTaken), to: previous)
            }
            holder = client
            attachedAt = Date()
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.columns, 80)
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.rows, 24)
            xpc_dictionary_set_string(reply, iGhostVTWireKey.processName, foreground)
            var resend = output.suffix(continuationWindow)
            if let value = xpc_dictionary_get_value(object, iGhostVTWireKey.outputOffset),
               case let shown = Int(xpc_uint64_get_value(value)),
               shown <= output.count, output.count - shown <= continuationWindow
            {
                resend = output.subdata(in: shown ..< output.count)
                xpc_dictionary_set_bool(reply, iGhostVTWireKey.outputResumed, true)
            }
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.outputOffset, UInt64(output.count))
            XPCWire.setData(resend, iGhostVTWireKey.data, in: reply)
            xpc_dictionary_set_value(reply, iGhostVTWireKey.attributes, xpc_dictionary_create(nil, nil, 0))
        case .write:
            if holder === client, let data = XPCWire.data(iGhostVTWireKey.data, in: object) {
                input.append(data)
            } else {
                refusedWrites += 1
                code = .unknownSession
            }
        case .detachSession, .closeSession:
            if holder === client {
                holder = nil
            }
        case .listSessions:
            xpc_dictionary_set_value(reply, iGhostVTWireKey.sessions, xpc_array_create(nil, 0))
        default:
            break
        }
        guard header.tag != 0 else { return }
        xpc_dictionary_set_int64(reply, iGhostVTWireKey.code, code.rawValue)
        send(reply, kind: .reply, tag: header.tag, to: client)
        if operation == iGhostVTOperation.listSessions.rawValue, client.isRelayed, let onRelayedList {
            self.onRelayedList = nil
            onRelayedList()
        }
    }

    /// Whether the tab's attach is out on the direct connection, unanswered.
    /// On `queue`.
    var isHoldingAttach: Bool {
        heldAttach != nil
    }

    func answerAttach() {
        queue.sync {
            heldAttach?()
            heldAttach = nil
        }
    }

    /// How often the tab's first connection, the relayed one, attached the
    /// session: once more when the session goes back to it. On `queue`.
    var relayedAttachCount: Int {
        clients[0].operations.filter { $0 == iGhostVTOperation.attachSession.rawValue }.count
    }

    /// `release` lets an attach go that the tab sent on its first direct
    /// connection, to land just ahead of the next `operation` on another. If
    /// that is an attach, the helper has yet to note that the session is
    /// this device's own, and the daemon refuses it.
    func land(strayAttach release: @escaping () -> Void, aheadOf operation: iGhostVTOperation) {
        queue.sync { strayAttach = (release, operation) }
    }

    /// The next attach over the relay is refused, or its connection drops.
    func fail(nextRelayedAttach failure: AttachFailure) {
        queue.sync { nextRelayedAttachFailure = failure }
    }

    /// Another device takes the session.
    func takeElsewhere() {
        queue.sync {
            isElsewhere = true
            guard let previous = holder else { return }
            holder = nil
            send(event(.sessionTaken), to: previous)
        }
    }

    /// Another program takes the foreground, as the session reports it. On
    /// `queue`.
    func setForeground(_ name: String) {
        foreground = name
        guard let holder else { return }
        let event = event(.processName)
        xpc_dictionary_set_string(event, iGhostVTWireKey.processName, name)
        send(event, to: holder)
    }

    private func event(_ kind: iGhostVTEvent) -> xpc_object_t {
        let event = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(event, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_uint64(event, iGhostVTWireKey.event, kind.rawValue)
        xpc_dictionary_set_uint64(event, iGhostVTWireKey.sessionID, sessionID)
        return event
    }

    private func send(_ object: xpc_object_t, kind: IOWire.Kind = .event, tag: UInt64 = 0, to client: Client) {
        guard client.isRelayed else {
            client.frames.send(kind, tag: tag, object: object)
            return
        }
        let due = Date().addingTimeInterval(relayDelay)
        let box = XPCBox(object)
        client.lane.async { [queue] in
            Thread.sleep(until: due)
            queue.async { client.frames.send(kind, tag: tag, object: box.object) }
        }
    }

    /// The session prints `bytes`, sent to whoever has it.
    func print(_ bytes: Data) {
        queue.async { [self] in
            output.append(bytes)
            guard let holder else { return }
            let event = event(.output)
            XPCWire.setData(bytes, iGhostVTWireKey.data, in: event)
            send(event, to: holder)
        }
    }

    func read<T>(_ body: (SessionHost) -> T) -> T {
        queue.sync { body(self) }
    }

    func stop() {
        queue.sync {
            for client in clients {
                client.frames.close(reason: "done")
            }
            for listener in listeners {
                listener.cancel()
            }
        }
    }
}

/// Accepts TCP connections and never says a word: a direct address that
/// does not answer.
final class SilentListener: @unchecked Sendable {
    let queue = DispatchQueue(label: "link-switch.silent")
    private let listener: NWListener
    /// Confined to `queue`.
    private(set) var connections: [(connection: NWConnection, isClosed: Locked<Bool>)] = []
    private(set) var endpoint: NWEndpoint!

    init() {
        listener = try! NWListener(using: .tcp, on: ListenerPort.free())
        let isListening = Locked(false)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let isClosed = Locked(false)
            connections.append((connection, isClosed))
            connection.start(queue: queue)
            drain(connection, isClosed: isClosed)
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

    private func drain(_ connection: NWConnection, isClosed: Locked<Bool>) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] _, _, isComplete, error in
            if isComplete || error != nil {
                isClosed.value = true
                return
            }
            self?.drain(connection, isClosed: isClosed)
        }
    }

    var count: Int {
        queue.sync { connections.count }
    }

    var closedCount: Int {
        queue.sync { connections.filter(\.isClosed.value).count }
    }

    func stop() {
        queue.sync {
            for entry in connections {
                entry.connection.cancel()
            }
            listener.cancel()
        }
    }
}

/// A relay configuration that reaches `endpoint` — the host's "relay"
/// listener, which TLS-PSK runs through end to end as through a relay.
func relayConfiguration(to endpoint: NWEndpoint) -> RelayConfiguration {
    guard case let .hostPort(_, port) = endpoint else { fatalError("a host and port") }
    let object: [String: Any] = [
        "format": RelayConfiguration.format,
        "version": RelayConfiguration.formatVersion,
        "endpoint": "127.0.0.1:\(port.rawValue)",
        "relayID": "linkswitch",
        "key": P256.Signing.PrivateKey().rawRepresentation.base64EncodedString(),
    ]
    let data = try! JSONSerialization.data(withJSONObject: object)
    return try! RelayConfiguration(data: data)
}

/// A remote tab's transport, and what its store would see of it.
final class Tab: @unchecked Sendable {
    let transport: XPCDaemonTransport
    let outputPosition: SessionOutputPosition
    let shown = Locked(Data())
    let states = Locked<[TerminalTransportState]>([])
    let processNames = Locked<[String]>([])
    let typed = Locked(Data())
    /// Set once the tab has stopped reading (`pauseAtNextOutput`).
    let isPaused = Locked(false)
    private let isPausingAtNextOutput = Locked(false)
    private let isTyping = Locked(false)
    private let hasStoppedTyping = Locked(true)

    /// `sessionID` nil: a new session. `outputPosition` is that of the tab's
    /// transport this one replaces, if it does.
    init(sessionID: UInt64?, outputPosition: SessionOutputPosition = SessionOutputPosition()) {
        self.outputPosition = outputPosition
        transport = XPCDaemonTransport(
            endpoint: .remote(hostID: hostID),
            resumeSessionID: sessionID,
            outputPosition: outputPosition,
        )
        transport.onEvent = { [shown, states, processNames, isPaused, isPausingAtNextOutput, weak transport] event in
            switch event {
            case let .received(data, replay):
                shown.mutate { replay ? ($0 = data) : $0.append(data) }
                if isPausingAtNextOutput.value {
                    isPausingAtNextOutput.value = false
                    transport?.setReceivingPaused(true)
                    isPaused.value = true
                }
            case let .state(state):
                states.mutate { $0.append(state) }
            case let .processName(name, _):
                processNames.mutate { $0.append(name) }
            default:
                break
            }
        }
    }

    var isConnected: Bool {
        states.value.last == .connected
    }

    var wasHeldElsewhere: Bool {
        states.value.contains { if case .heldElsewhere = $0 { true } else { false } }
    }

    /// Stops reading as the next output shows: on the transport's queue, so
    /// the connection the tab is on by then reads nothing after it.
    func pauseAtNextOutput() {
        isPausingAtNextOutput.value = true
    }

    /// Keystrokes every few milliseconds until `stopTyping`.
    func startTyping() {
        isTyping.value = true
        hasStoppedTyping.value = false
        Thread.detachNewThread { [self] in
            var count = 0
            while isTyping.value {
                let key = Data("k\(count);".utf8)
                typed.mutate { $0.append(key) }
                transport.send(key)
                count += 1
                Thread.sleep(forTimeInterval: 0.003)
            }
            hasStoppedTyping.value = true
        }
    }

    /// Returns once the last key has been sent.
    func stopTyping() {
        isTyping.value = false
        _ = waitUntil(promptly) { hasStoppedTyping.value }
    }
}

/// Output every few milliseconds — or `chunk` bytes at a time — until the
/// returned flag is cleared.
func keepPrinting(_ host: SessionHost, chunk: Int? = nil, every interval: TimeInterval = 0.003) -> Locked<Bool> {
    let isPrinting = Locked(true)
    Thread.detachNewThread {
        var count = 0
        while isPrinting.value {
            let line = Data("o\(count);".utf8)
            host.print(chunk.map { Data(repeating: UInt8(ascii: "x"), count: max(0, $0 - line.count)) + line } ?? line)
            count += 1
            Thread.sleep(forTimeInterval: interval)
        }
    }
    return isPrinting
}
