import Dispatch
import Foundation
import Network

/// A slow link in front of the relay, on loopback: every byte through it
/// waits `oneWay` in each direction, and a new connection's first bytes wait
/// a round trip more, as TCP's handshake would hold them. Order is kept;
/// nothing is lost. Meant for latency, not volume: it reads as fast as bytes
/// come and holds them all.
final class DelayProxy {
    let oneWay: TimeInterval
    private(set) var port: UInt16 = 0
    private let upstream: NWEndpoint
    private let queue = DispatchQueue(label: "relay-harness.delay", qos: .userInteractive)
    private var listener: NWListener?
    private var links: [ObjectIdentifier: DelayedLink] = [:]

    init(to upstream: NWEndpoint, oneWay: TimeInterval) {
        self.upstream = upstream
        self.oneWay = oneWay
        let parameters = Self.parameters()
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: ListenerPort.free())
        let listener = try! NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            if case .ready = state {
                self?.port = listener?.port?.rawValue ?? 0
                ready.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.carry(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
        _ = ready.wait(timeout: .now() + 5)
    }

    static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        return NWParameters(tls: nil, tcp: tcp)
    }

    private func carry(_ inbound: NWConnection) {
        let outbound = NWConnection(to: upstream, using: Self.parameters())
        let link = DelayedLink(inbound: inbound, outbound: outbound, oneWay: oneWay, queue: queue)
        let id = ObjectIdentifier(link)
        links[id] = link
        link.onEnded = { [weak self] in
            self?.links.removeValue(forKey: id)
        }
        link.start()
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            for link in links.values {
                link.end()
            }
            links.removeAll()
        }
    }
}

/// One connection through a `DelayProxy`: two ordered queues of bytes,
/// each let go at its time.
private final class DelayedLink {
    private let inbound: NWConnection
    private let outbound: NWConnection
    private let oneWay: TimeInterval
    private let queue: DispatchQueue
    private let openedAt = DispatchTime.now()
    private lazy var toUpstream = DelayedPipe(destination: outbound, queue: queue) { [weak self] in self?.end() }
    private lazy var toClient = DelayedPipe(destination: inbound, queue: queue) { [weak self] in self?.end() }
    private var isEnded = false
    var onEnded: (() -> Void)?

    init(inbound: NWConnection, outbound: NWConnection, oneWay: TimeInterval, queue: DispatchQueue) {
        self.inbound = inbound
        self.outbound = outbound
        self.oneWay = oneWay
        self.queue = queue
    }

    func start() {
        for connection in [inbound, outbound] {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.end()
                default: break
                }
            }
            connection.start(queue: queue)
        }
        // The client's first bytes leave once its SYN and the SYN-ACK have
        // crossed the link: a round trip after it began.
        let handshakeDone = openedAt + 2 * oneWay
        read(from: inbound, into: toUpstream) { [oneWay] in max(.now(), handshakeDone) + oneWay }
        read(from: outbound, into: toClient) { [oneWay] in .now() + oneWay }
    }

    private func read(from source: NWConnection, into pipe: DelayedPipe, releaseAt: @escaping () -> DispatchTime) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !isEnded else { return }
            if let data, !data.isEmpty {
                pipe.push(data, at: releaseAt())
            }
            if isComplete || error != nil {
                pipe.push(nil, at: releaseAt())
            } else {
                read(from: source, into: pipe, releaseAt: releaseAt)
            }
        }
    }

    func end() {
        guard !isEnded else { return }
        isEnded = true
        inbound.forceCancel()
        outbound.forceCancel()
        onEnded?()
        onEnded = nil
    }
}

/// Bytes waiting to be written, each with when; `nil` is the end of the
/// stream.
private final class DelayedPipe {
    private let destination: NWConnection
    private let queue: DispatchQueue
    private let onEnd: () -> Void
    private var pending: [(at: DispatchTime, data: Data?)] = []
    private var isScheduled = false
    /// Strict, with no leeway: a coalesced timer adds tens of milliseconds
    /// to a link that is meant to have exactly `oneWay`.
    private let timer: DispatchSourceTimer

    init(destination: NWConnection, queue: DispatchQueue, onEnd: @escaping () -> Void) {
        self.destination = destination
        self.queue = queue
        self.onEnd = onEnd
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.setEventHandler { [weak self] in
            self?.drain()
        }
        timer.activate()
    }

    deinit {
        timer.cancel()
    }

    func push(_ data: Data?, at time: DispatchTime) {
        // Never before what is already waiting: the order is the stream's.
        let time = max(time, pending.last?.at ?? time)
        pending.append((time, data))
        schedule()
    }

    private func schedule() {
        guard !isScheduled, let next = pending.first else { return }
        isScheduled = true
        timer.schedule(deadline: next.at, repeating: .never, leeway: .nanoseconds(0))
    }

    private func drain() {
        isScheduled = false
        let now = DispatchTime.now()
        while let next = pending.first, next.at <= now {
            pending.removeFirst()
            guard let data = next.data else {
                // Let what was written go out before the close.
                destination.send(content: nil, isComplete: true, completion: .contentProcessed { [onEnd] _ in onEnd() })
                pending.removeAll()
                return
            }
            destination.send(content: data, completion: .idempotent)
        }
        schedule()
    }
}
