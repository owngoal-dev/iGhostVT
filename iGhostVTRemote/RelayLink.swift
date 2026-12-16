import CryptoKit
import Dispatch
import Foundation
import Network

/// Maintains host registration at a relay (`Relay/PROTOCOL.md`) and splices accepted callbacks
/// into `RemoteService`'s loopback TLS listener so end-to-end TLS/proof stays identical to LAN links.
protocol RelayLinkHost: AnyObject {
    var queue: DispatchQueue { get }
    var relayHostID: String { get }
    var hostName: String { get }
    /// Where a call back is spliced to; nil while the listener is down.
    var relayListenerPort: UInt16? { get }
    func noteRelayArrival(from address: String?)
}

final class RelayLink: @unchecked Sendable {
    private unowned let service: any RelayLinkHost
    private let queue: DispatchQueue
    let configuration: RelayConfiguration
    private let hostKey: P256.Signing.PrivateKey

    private(set) var state = RelayState.connecting
    /// What went wrong, for the settings page; nil while registered.
    private(set) var message: String?

    private var control: RelayControlConnection?
    private var generation = 0
    private var isStopped = false
    private var retryDelay: TimeInterval = 1
    private var lastHeard = Date()
    private var heartbeat: DispatchSourceTimer?
    private let pathMonitor = NWPathMonitor()
    private var lastPathSignature: String?

    /// Concurrency cap and bounded queue for incoming callback tickets (dropped once past `ticketLifetime`).
    /// As many at once as the relay listener lets handshake
    /// (`RemoteAccess.maximumUnauthenticatedConnections`), so tabs restored together
    /// connect together instead of in waves a round trip apart.
    private var callbacksInFlight = 0
    private static let maximumCallbacksInFlight = RemoteAccess.maximumUnauthenticatedConnections
    private var waitingCallbacks: [(ticket: String, from: String?, at: Date)] = []
    private static let maximumWaitingCallbacks = 32
    private static let ticketLifetime: TimeInterval = 10
    /// Application-level relay heartbeat (TCP keepalive can be spoofed by container/proxy hops). Settable for tests.
    nonisolated(unsafe) static var pingInterval: TimeInterval = 60
    nonisolated(unsafe) static var pongTimeout: TimeInterval = 20
    private static let maximumRetryDelay: TimeInterval = 60

    /// Legs parked at the relay (`Relay/internal/relay/park.go`): signed
    /// connections waiting there, so an app's connection is joined to one at
    /// once instead of after a call back, two round trips to the relay
    /// sooner. As many as the registration's hello offers, at most
    /// `maximumParkedLegs`; a relay that offers none (1.6) is never asked,
    /// one that is full is asked again later, and one that refuses this
    /// host's signature is not asked again on this registration. Every leg
    /// ends with the registration.
    private static let maximumParkedLegs = 2
    private var parkedLegTarget = 0
    /// Dialling, waiting for the relay's answer, or parked; by a number of
    /// their own.
    private var parkedLegs: [Int: ParkedLeg] = [:]
    private var lastParkedLeg = 0
    private var parkRetryDelay: TimeInterval = 1
    private var isParkRetryScheduled = false
    /// The relay expires a parked leg after minutes; one it lets go of
    /// sooner was cut, and the next waits `parkRetryDelay`.
    private static let shortestParkedLife: TimeInterval = 10

    /// For tests: legs dialling or parked, and the app connections that
    /// came through one.
    var parkedLegCount: Int {
        parkedLegs.count
    }

    private(set) var joinedLegCount = 0

    /// Parked legs cost keepalives and a dial every few minutes: none on a
    /// metered or Low Data path, or in Low Power Mode, where app
    /// connections are called back for as before parking. The path counts
    /// as metered until the monitor's first report.
    private var isPathFrugal = true
    private var isLowPowerMode = false
    private var powerObserver: (any NSObjectProtocol)?
    private var mayPark: Bool {
        !isPathFrugal && !isLowPowerMode
    }

    let spliceQueue = DispatchQueue(label: "wiki.qaq.ighostvt.remote.relay", qos: .userInitiated)

    init(service: any RelayLinkHost, configuration: RelayConfiguration, hostKey: Data) throws {
        self.service = service
        queue = service.queue
        self.configuration = configuration
        self.hostKey = try P256.Signing.PrivateKey(rawRepresentation: hostKey)
    }

    func start() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            self?.pathChanged(path)
        }
        pathMonitor.start(queue: queue)
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil,
        ) { [weak self] _ in
            guard let self else { return }
            let isEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
            queue.async { self.lowPowerModeChanged(isEnabled) }
        }
        connect()
    }

    func stop() {
        isStopped = true
        generation += 1
        pathMonitor.cancel()
        if let powerObserver {
            NotificationCenter.default.removeObserver(powerObserver)
        }
        heartbeat?.cancel()
        heartbeat = nil
        control?.close()
        control = nil
        dropParkedLegs()
    }

    /// Registers again — the host's name changed and the relay's list
    /// should say so.
    func register() {
        guard !isStopped, state == .registered || state == .connecting || state == .failed else { return }
        retryDelay = 1
        connect()
    }

    // MARK: - Registration

    private func connect() {
        control?.close()
        heartbeat?.cancel()
        heartbeat = nil
        dropParkedLegs()
        generation += 1
        let generation = generation
        state = .connecting
        let control = RelayControlConnection(configuration: configuration, queue: queue)
        self.control = control
        control.start { [weak self] ready in
            guard let self, generation == self.generation else { return }
            if case let .failure(error) = ready {
                return failed(error)
            }
            control.receiveHello(expecting: configuration.relayID) { [weak self] hello in
                guard let self, generation == self.generation else { return }
                switch hello {
                case let .failure(error):
                    failed(error)
                case let .success(nonce):
                    sendRegistration(over: control, nonce: nonce, generation: generation)
                }
            }
        }
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, generation == self.generation, state == .connecting else { return }
            failed(.unreachable("no answer in 15 s"))
        }
    }

    private func sendRegistration(over control: RelayControlConnection, nonce: String, generation: Int) {
        let hostID = service.relayHostID
        let signed = RelayControl.signedMessage(
            role: .host,
            relayID: configuration.relayID,
            nonce: nonce,
            parameter: hostID,
        )
        guard let signature = RelayControl.sign(signed, with: configuration.signingKey),
              let hostSignature = RelayControl.sign(signed, with: hostKey)
        else { return failed(.malformed("could not sign")) }
        control.send([
            "role": RelayControl.Role.host.rawValue,
            "hostID": hostID,
            "name": service.hostName,
            "appVersion": RemoteAccess.wireVersion,
            "hostKey": hostKey.publicKey.derRepresentation.base64EncodedString(),
            "sig": signature,
            "hostSig": hostSignature,
        ])
        control.receiveAnswer { [weak self] answer in
            guard let self, generation == self.generation else { return }
            switch answer {
            case let .failure(error):
                failed(error)
            case .success:
                state = .registered
                message = nil
                retryDelay = 1
                lastHeard = Date()
                RemoteLog.log("registered with relay \(configuration.name) at \(configuration.endpointDescription)")
                startHeartbeat(generation: generation)
                readFrames(from: control, generation: generation)
                parkedLegTarget = min(Self.maximumParkedLegs, control.parkLegs)
                parkLegs(generation: generation)
            }
        }
    }

    private func readFrames(from control: RelayControlConnection, generation: Int) {
        control.receiveFrame { [weak self] result in
            guard let self, generation == self.generation else { return }
            switch result {
            case let .failure(error):
                failed(error)
            case let .success(frame):
                lastHeard = Date()
                switch frame["type"] as? String {
                case "incoming":
                    if let ticket = frame["ticket"] as? String {
                        callBack(ticket: ticket, from: frame["from"] as? String)
                    }
                case "ping":
                    control.send(["type": "pong"])
                case "superseded":
                    // Another machine has this host's identity and key — a
                    // copied state file. Reconnecting would push it off,
                    // and it would push back, for ever.
                    stopRetrying(
                        .conflict,
                        "Another device registered at the relay as this one. It may be a copy of this device; remote access there needs a fresh identity.",
                    )
                    RemoteLog.log("relay: another device took over this host's registration")
                    return
                default:
                    break
                }
                readFrames(from: control, generation: generation)
            }
        }
    }

    private func startHeartbeat(generation: Int) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.pingInterval, repeating: Self.pingInterval)
        timer.setEventHandler { [weak self] in
            guard let self, generation == self.generation, let control else { return }
            let sentAt = Date()
            control.send(["type": "ping"])
            queue.asyncAfter(deadline: .now() + Self.pongTimeout) { [weak self] in
                guard let self, generation == self.generation, lastHeard < sentAt else { return }
                failed(.unreachable("no answer from the relay in \(Int(Self.pongTimeout)) s"))
            }
        }
        heartbeat = timer
        timer.activate()
    }

    private func failed(_ error: RelayError) {
        guard !isStopped else { return }
        control?.close()
        control = nil
        heartbeat?.cancel()
        heartbeat = nil
        dropParkedLegs()
        switch error {
        case let .version(relay):
            RemoteLog.log("relay speaks protocol \(relay), this host \(RelayControl.protocolVersion)")
            return stopRetrying(
                .versionMismatch,
                "The relay runs another version (protocol \(relay); this device needs \(RelayControl.protocolVersion)). Update the relay or iGhostVT so they match.",
            )
        case .refused("hostKey"):
            RemoteLog.log("relay: this host id belongs to another host key")
            return stopRetrying(
                .conflict,
                "The relay knows this device by another key. Ask its owner to run “ighostvt-relay forget” for this device.",
            )
        case .refused("auth"), .refused("relayID"):
            message = "The relay did not accept this configuration. Import the current one from the relay."
        case .refused("full"):
            message = "The relay has as many devices as it allows."
        case let .unreachable(reason):
            message = "Unable to reach the relay."
            RemoteLog.log("relay \(configuration.endpointDescription): \(reason)")
        case let .refused(reason), let .malformed(reason):
            message = "The relay refused this device (\(reason))."
        }
        state = .failed
        let jitter = Double.random(in: 0.8 ... 1.2)
        let delay = retryDelay * jitter
        retryDelay = min(retryDelay * 2, Self.maximumRetryDelay)
        let generation = generation
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !isStopped, generation == self.generation, state == .failed else { return }
            connect()
        }
    }

    private func stopRetrying(_ state: RelayState, _ message: String) {
        generation += 1
        control?.close()
        control = nil
        heartbeat?.cancel()
        heartbeat = nil
        dropParkedLegs()
        self.state = state
        self.message = message
    }

    /// Another network: the control connection most likely died with the
    /// old one, and waiting for keepalive to say so costs half a minute.
    private func pathChanged(_ path: NWPath) {
        let signature = path.status == .satisfied
            ? path.availableInterfaces.map(\.name).joined(separator: ",")
            : "unsatisfied"
        defer { lastPathSignature = signature }
        // With no path at all the last one's terms stand.
        let isFrugal = path.status == .satisfied ? path.isExpensive || path.isConstrained : isPathFrugal
        guard let previous = lastPathSignature, previous != signature, path.status == .satisfied,
              !isStopped, state != .conflict, state != .versionMismatch
        else { return parkingConditionsChanged(isPathFrugal: isFrugal) }
        RemoteLog.log("network changed, registering with the relay again")
        retryDelay = 1
        isPathFrugal = isFrugal
        connect()
    }

    // MARK: - Calls back

    /// An app wants this host: dial the relay, claim the ticket, and splice
    /// the stream into the relay listener.
    private func callBack(ticket: String, from: String?) {
        guard waitingCallbacks.count < Self.maximumWaitingCallbacks else {
            RemoteLog.log("relay: dropped a connection request, \(waitingCallbacks.count) waiting")
            return
        }
        waitingCallbacks.append((ticket, from, Date()))
        startWaitingCallbacks()
    }

    private func startWaitingCallbacks() {
        while callbacksInFlight < Self.maximumCallbacksInFlight, !waitingCallbacks.isEmpty {
            let next = waitingCallbacks.removeFirst()
            guard Date().timeIntervalSince(next.at) < Self.ticketLifetime else { continue }
            startCallBack(ticket: next.ticket, from: next.from)
        }
    }

    private func startCallBack(ticket: String, from: String?) {
        guard let port = service.relayListenerPort else {
            RemoteLog.log("relay: dropped a connection request, the relay listener is not up")
            return
        }
        let message = RelayControl.signedMessage(role: .accept, relayID: configuration.relayID, nonce: "", parameter: ticket)
        guard let signature = RelayControl.sign(message, with: hostKey) else { return }
        callbacksInFlight += 1
        let control = RelayControlConnection(configuration: configuration, queue: spliceQueue)
        let finished = Once { [weak self] in
            self?.queue.async { [weak self] in
                guard let self else { return }
                self.callbacksInFlight -= 1
                self.startWaitingCallbacks()
            }
        }
        spliceQueue.asyncAfter(deadline: .now() + 15) {
            if finished.run() {
                control.close()
            }
        }
        let relayID = configuration.relayID
        let spliceQueue = spliceQueue
        control.start { [weak self] ready in
            let link = self
            guard case .success = ready else {
                if finished.run() { control.close() }
                return
            }
            // The ticket is fresh on its own: the claim goes out with the
            // opening, not after the relay's challenge.
            control.send(["role": RelayControl.Role.accept.rawValue, "ticket": ticket, "hostSig": signature])
            control.receiveHello(expecting: relayID) { hello in
                guard case .success = hello else {
                    if finished.run() { control.close() }
                    return
                }
                control.receiveAnswer { answer in
                    guard case .success = answer else {
                        // The app went away, or the ticket did: nothing to
                        // splice, and nothing reaches the listener.
                        if finished.run() { control.close() }
                        return
                    }
                    let relayed = control.detach()
                    link?.queue.async {
                        link?.service.noteRelayArrival(from: from)
                    }
                    let loopback = NWConnection(
                        host: "127.0.0.1",
                        port: NWEndpoint.Port(rawValue: port) ?? .any,
                        using: RelaySplice.loopbackParameters(),
                    )
                    let splice = RelaySplice(relayed, loopback, queue: spliceQueue)
                    splice.onSettled = { _ in _ = finished.run() }
                    splice.start()
                }
            }
        }
    }
}

// MARK: - Parked legs

extension RelayLink {
    /// Low Power Mode turned on or off.
    func lowPowerModeChanged(_ isEnabled: Bool) {
        parkingConditionsChanged(isLowPowerMode: isEnabled)
    }

    /// Lets the parked legs go when parking stops being worth it, and parks
    /// again when it is.
    private func parkingConditionsChanged(isPathFrugal: Bool? = nil, isLowPowerMode: Bool? = nil) {
        let mayParkBefore = mayPark
        self.isPathFrugal = isPathFrugal ?? self.isPathFrugal
        self.isLowPowerMode = isLowPowerMode ?? self.isLowPowerMode
        guard mayPark != mayParkBefore else { return }
        if mayPark {
            parkLegs(generation: generation)
        } else {
            closeParkedLegs()
        }
    }

    private func parkLegs(generation: Int) {
        while generation == self.generation, state == .registered, mayPark, !isParkRetryScheduled,
              parkedLegs.count < parkedLegTarget
        {
            lastParkedLeg += 1
            let number = lastParkedLeg
            let leg = ParkedLeg(configuration: configuration, queue: spliceQueue)
            parkedLegs[number] = leg
            leg.start(hostID: service.relayHostID, hostKey: hostKey) { [weak self] end in
                guard let self else {
                    if case let .joined(connection, _) = end {
                        connection.forceCancel()
                    }
                    return
                }
                queue.async { self.parkedLegEnded(number, generation: generation, end) }
            }
        }
    }

    private func parkedLegEnded(_ number: Int, generation: Int, _ end: ParkedLeg.End) {
        guard parkedLegs.removeValue(forKey: number) != nil, generation == self.generation else {
            // Its registration ended while it was joined: the relay sends
            // the app's connection to the one after.
            if case let .joined(connection, _) = end {
                spliceQueue.async { connection.forceCancel() }
            }
            return
        }
        switch end {
        case let .joined(connection, from):
            parkRetryDelay = 1
            joinedLegCount += 1
            splice(connection, from: from)
        case let .closed(parkedFor):
            guard let parkedFor, parkedFor >= Self.shortestParkedLife else {
                return retryParking(generation: generation)
            }
            parkRetryDelay = 1
        case .refused("full"), .refused("invalid"):
            // Slots the relay has not yet seen freed (its keepalive can
            // notice a dead leg after the host's did), or a registration it
            // has not caught up with: both pass.
            return retryParking(generation: generation)
        case let .refused(reason):
            parkedLegTarget = 0
            RemoteLog.log("relay: refused a parked connection (\(reason)); app connections wait for a call back")
            return
        }
        parkLegs(generation: generation)
    }

    private func retryParking(generation: Int) {
        guard !isParkRetryScheduled else { return }
        isParkRetryScheduled = true
        let delay = parkRetryDelay * Double.random(in: 0.8 ... 1.2)
        parkRetryDelay = min(parkRetryDelay * 2, Self.maximumRetryDelay)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, generation == self.generation else { return }
            isParkRetryScheduled = false
            parkLegs(generation: generation)
        }
    }

    /// An app's connection, joined to a parked leg: into the relay
    /// listener, as a call back's is. Without the listener the leg closes
    /// unanswered, and the relay offers the connection as a ticket.
    private func splice(_ relayed: NWConnection, from: String?) {
        let spliceQueue = spliceQueue
        guard let port = service.relayListenerPort.flatMap(NWEndpoint.Port.init(rawValue:)) else {
            return spliceQueue.async { relayed.forceCancel() }
        }
        service.noteRelayArrival(from: from)
        spliceQueue.async {
            let loopback = NWConnection(host: "127.0.0.1", port: port, using: RelaySplice.loopbackParameters())
            RelaySplice(relayed, loopback, queue: spliceQueue).start()
        }
    }

    /// The registration ended: its legs go, and the next one's hello says
    /// how many to park.
    private func dropParkedLegs() {
        closeParkedLegs()
        parkedLegTarget = 0
        parkRetryDelay = 1
        isParkRetryScheduled = false
    }

    private func closeParkedLegs() {
        let legs = parkedLegs.values
        parkedLegs.removeAll()
        for leg in legs {
            leg.close()
        }
    }
}

/// One leg parked at the relay: dialled, signed against this connection's
/// challenge, then waiting for the `incoming` that joins an app's
/// connection to it. Everything runs on `queue`; `onEnd` is called once,
/// there.
final class ParkedLeg: @unchecked Sendable {
    enum End {
        /// An app's connection, and where it came from.
        case joined(NWConnection, from: String?)
        /// Closed, by either end, after this long parked; nil when it never
        /// was.
        case closed(parkedFor: TimeInterval?)
        /// The relay said no.
        case refused(String)
    }

    private let control: RelayControlConnection
    private let queue: DispatchQueue
    private let relayID: String
    private var parkedAt: Date?
    private var onEnd: ((End) -> Void)?

    /// Until the relay's answer, as a call back has.
    private static let answerLimit: TimeInterval = 15

    init(configuration: RelayConfiguration, queue: DispatchQueue) {
        control = RelayControlConnection(configuration: configuration, queue: queue)
        self.queue = queue
        relayID = configuration.relayID
    }

    func start(hostID: String, hostKey: P256.Signing.PrivateKey, onEnd: @escaping (End) -> Void) {
        queue.async { [self] in
            self.onEnd = onEnd
            queue.asyncAfter(deadline: .now() + Self.answerLimit) { [self] in
                if parkedAt == nil {
                    end(.closed(parkedFor: nil))
                }
            }
            control.start { [self] ready in
                guard case .success = ready else { return end(.closed(parkedFor: nil)) }
                control.receiveHello(expecting: relayID) { [self] hello in
                    guard case let .success(nonce) = hello else { return end(.closed(parkedFor: nil)) }
                    let message = RelayControl.signedMessage(role: .park, relayID: relayID, nonce: nonce, parameter: hostID)
                    guard let signature = RelayControl.sign(message, with: hostKey) else {
                        return end(.refused("could not sign"))
                    }
                    control.send(["role": RelayControl.Role.park.rawValue, "hostID": hostID, "hostSig": signature])
                    control.receiveAnswer { [self] answer in
                        switch answer {
                        case .success:
                            parked()
                        case let .failure(.refused(reason)):
                            end(.refused(reason))
                        case .failure:
                            end(.closed(parkedFor: nil))
                        }
                    }
                }
            }
        }
    }

    private func parked() {
        let parkedAt = Date()
        self.parkedAt = parkedAt
        control.receiveFrame { [self] frame in
            guard case let .success(frame) = frame, frame["type"] as? String == "incoming" else {
                return end(.closed(parkedFor: Date().timeIntervalSince(parkedAt)))
            }
            end(.joined(control.detach(), from: frame["from"] as? String))
        }
    }

    /// Closes it, unless it is joined already; from any queue.
    func close() {
        queue.async { [self] in
            end(.closed(parkedFor: nil))
        }
    }

    private func end(_ outcome: End) {
        guard let onEnd else { return }
        self.onEnd = nil
        if case .joined = outcome {} else {
            control.close()
        }
        onEnd(outcome)
    }
}

/// Two connections, each one's bytes written to the other, until either
/// ends — then both end, nothing left half open: the end is passed on behind
/// the last bytes, a device's detach or close among them, and the other side
/// is given `lastBytesLimit` to take those and end too. A read waits for the
/// write before it, so a side that does not read slows the side that writes
/// instead of filling memory here.
final class RelaySplice {
    private let first: NWConnection
    private let second: NWConnection
    private let queue: DispatchQueue
    private var isEnded = false
    /// Both sides are up, and each is read until it ends.
    private var isPumping = false
    private var endedSourceCount = 0
    private var isEnding = false
    /// Once: true when both sides are up, false when it ended before that.
    var onSettled: ((Bool) -> Void)?
    /// Holds itself while running: nothing else does.
    private var retained: RelaySplice?
    private var lastActivity = Date()

    private static let chunkByteCount = 64 * 1024
    /// A device pings a quiet link every `RemoteAccess.linkPingInterval`,
    /// so a splice that carried nothing for this long is dead end to end,
    /// whatever TCP says — a proxy on the way keeps answering keepalive
    /// for a relay that is gone.
    static let idleLimit = RemoteAccess.deviceSilenceLimit + 15
    static let lastBytesLimit: TimeInterval = 2

    /// The hop into the relay listener, without Nagle like every other
    /// remote-access hop (`RemoteTLS.tcpOptions`): Nagle holds a small write
    /// behind one not yet acknowledged, and a key typed into a program that
    /// does not echo gets no reply to carry that ACK.
    static func loopbackParameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        return NWParameters(tls: nil, tcp: tcp)
    }

    /// `first` is already started (on `queue`); `second` is not.
    init(_ first: NWConnection, _ second: NWConnection, queue: DispatchQueue) {
        self.first = first
        self.second = second
        self.queue = queue
    }

    func start() {
        retained = self
        first.stateUpdateHandler = { [weak self] state in
            self?.stateChanged(state)
        }
        second.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                settle(true)
                isPumping = true
                pump(from: first, to: second)
                pump(from: second, to: first)
                watchIdle()
            }
            stateChanged(state)
        }
        second.start(queue: queue)
    }

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .failed where isPumping:
            endSoon()
        case .failed, .cancelled, .waiting:
            end()
        default:
            break
        }
    }

    private func settle(_ isUp: Bool) {
        let settled = onSettled
        onSettled = nil
        settled?(isUp)
    }

    private func watchIdle() {
        queue.asyncAfter(deadline: .now() + Self.idleLimit / 4) { [weak self] in
            guard let self, !isEnded else { return }
            if Date().timeIntervalSince(lastActivity) > Self.idleLimit {
                end()
            } else {
                watchIdle()
            }
        }
    }

    private func pump(from source: NWConnection, to destination: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: Self.chunkByteCount) { [weak self] data, _, isComplete, error in
            guard let self, !isEnded else { return }
            lastActivity = Date()
            if isComplete || error != nil {
                destination.send(content: data, contentContext: .finalMessage, completion: .idempotent)
                endedSourceCount += 1
                return endedSourceCount == 2 ? end() : endSoon()
            }
            guard let data, !data.isEmpty else {
                return pump(from: source, to: destination)
            }
            destination.send(content: data, completion: .contentProcessed { [weak self] sendError in
                guard let self, !isEnded else { return }
                if sendError != nil {
                    // Gone, though what it sent before may still be unread:
                    // its own pump says when it has ended. This one drops
                    // what it reads until then.
                    endSoon()
                }
                pump(from: source, to: destination)
            })
        }
    }

    /// Ends in `lastBytesLimit`, if both sides have not ended before: one
    /// that stopped reading, or keeps its side open, holds nothing here.
    private func endSoon() {
        guard !isEnding else { return }
        isEnding = true
        queue.asyncAfter(deadline: .now() + Self.lastBytesLimit) { [weak self] in
            self?.end()
        }
    }

    private func end() {
        guard !isEnded else { return }
        isEnded = true
        settle(false)
        first.stateUpdateHandler = nil
        second.stateUpdateHandler = nil
        // Use `forceCancel` instead of graceful close to avoid bidirectional full-buffer deadlocks.
        first.forceCancel()
        second.forceCancel()
        retained = nil
    }
}

/// A closure that runs at most once, from any thread. `run` says whether
/// this call was the one.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var body: (() -> Void)?

    init(_ body: @escaping () -> Void) {
        self.body = body
    }

    @discardableResult
    func run() -> Bool {
        lock.lock()
        let body = body
        self.body = nil
        lock.unlock()
        body?()
        return body != nil
    }
}
