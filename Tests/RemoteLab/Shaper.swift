import Foundation
import Network

/// A longer path to the host, in this process: a loopback listener whose
/// every connection is spliced, byte for byte, to the real target — an
/// address, a Bonjour service, the relay — each direction held back half
/// the added round trip. The client's own TCP handshake ends here, so the
/// first bytes toward the target wait one round trip more, as they would
/// behind a SYN on that path.
///
/// `cut(for:)` delivers nothing either way for a while, both legs left up,
/// as `netem-proxy.py`'s blackouts do; a connection made meanwhile reaches
/// the target only once it is over. A client that gives a connection up
/// ends it at once, what it still had queued dropped: what it sent into a
/// cut never arrives, and no handshake it abandoned reaches the target
/// later to take one of the host's unauthenticated slots.
final class Shaper: @unchecked Sendable {
    private let queue = DispatchQueue(label: "remote-lab.shaper")
    private let target: NWEndpoint
    private let oneWay: UInt64
    private let roundTrip: UInt64
    private var listener: NWListener?
    private var splices: [ObjectIdentifier: Splice] = [:]
    /// Uptime nanoseconds; nothing is delivered before it.
    private var cutUntil: UInt64 = 0
    private(set) var endpoint: NWEndpoint = .hostPort(host: "127.0.0.1", port: .any)

    init(target: NWEndpoint, roundTripMilliseconds: Double) {
        self.target = target
        roundTrip = UInt64(max(0, roundTripMilliseconds) * 1_000_000)
        oneWay = roundTrip / 2
    }

    /// Starts listening; false if it cannot.
    func start() -> Bool {
        let parameters = Self.parameters()
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: ListenerPort.free())
        guard let listener = try? NWListener(using: parameters) else { return false }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        guard let port = listener.port, port.rawValue != 0 else {
            listener.cancel()
            return false
        }
        self.listener = listener
        endpoint = .hostPort(host: "127.0.0.1", port: port)
        return true
    }

    /// Delivers nothing for `seconds` from now; when the path comes back.
    func cut(for seconds: Double) -> DispatchTime {
        queue.sync {
            cutUntil = DispatchTime.now().uptimeNanoseconds + UInt64(seconds * 1_000_000_000)
            return DispatchTime(uptimeNanoseconds: cutUntil)
        }
    }

    private static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = false
        return parameters
    }

    private func accept(_ client: NWConnection) {
        let now = DispatchTime.now().uptimeNanoseconds
        let upstream = NWConnection(to: target, using: Self.parameters())
        let dialAt = max(now, cutUntil)
        let splice = Splice(client: client, upstream: upstream, shaper: self, handshakeUntil: dialAt + roundTrip)
        splices[ObjectIdentifier(splice)] = splice
        splice.start(dialAt: dialAt)
    }

    fileprivate func ended(_ splice: Splice) {
        splices.removeValue(forKey: ObjectIdentifier(splice))
    }

    // MARK: - One connection

    /// A client connection and its own to the target.
    fileprivate final class Splice {
        let client: NWConnection
        let upstream: NWConnection
        unowned let shaper: Shaper
        private(set) var up: Lane!
        private(set) var down: Lane!
        private let dial: DispatchSourceTimer
        private var isOver = false

        init(client: NWConnection, upstream: NWConnection, shaper: Shaper, handshakeUntil: UInt64) {
            self.client = client
            self.upstream = upstream
            self.shaper = shaper
            dial = DispatchSource.makeTimerSource(flags: .strict, queue: shaper.queue)
            up = Lane(from: client, to: upstream, splice: self, notBefore: handshakeUntil, endsWithSender: true)
            down = Lane(from: upstream, to: client, splice: self, notBefore: 0, endsWithSender: false)
        }

        func start(dialAt: UInt64) {
            client.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    up.read()
                    down.becameWritable()
                case .failed, .cancelled, .waiting:
                    end()
                default:
                    break
                }
            }
            upstream.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    down.read()
                    up.becameWritable()
                case .failed, .cancelled, .waiting:
                    end()
                default:
                    break
                }
            }
            client.start(queue: shaper.queue)
            // Strict: a plain `asyncAfter` that far out can fire a second late.
            dial.setEventHandler { [weak self] in
                guard let self, !isOver else { return }
                upstream.start(queue: shaper.queue)
            }
            dial.schedule(deadline: DispatchTime(uptimeNanoseconds: dialAt), leeway: .microseconds(50))
            dial.activate()
        }

        func end() {
            guard !isOver else { return }
            isOver = true
            dial.cancel()
            up.stop()
            down.stop()
            client.cancel()
            upstream.cancel()
            shaper.ended(self)
        }
    }

    /// One direction: read as it comes, written once due, in order.
    fileprivate final class Lane {
        private static let pauseByteCount = 4 << 20
        private let from: NWConnection
        private let to: NWConnection
        private unowned let splice: Splice
        private let notBefore: UInt64
        /// The client's lane: its close ends the splice at once rather than
        /// reaching the target in turn.
        private let endsWithSender: Bool
        private let timer: DispatchSourceTimer
        /// `nil` data: the sender closed.
        private var items: [(due: UInt64, data: Data?)] = []
        private var lastDue: UInt64 = 0
        /// Queued here or handed to `to` and not yet processed by it.
        private var queuedByteCount = 0
        private var isReading = false
        private var isPaused = false
        private var isWritable = false
        private var isStopped = false

        init(from: NWConnection, to: NWConnection, splice: Splice, notBefore: UInt64, endsWithSender: Bool) {
            self.from = from
            self.to = to
            self.splice = splice
            self.notBefore = notBefore
            self.endsWithSender = endsWithSender
            timer = DispatchSource.makeTimerSource(flags: .strict, queue: splice.shaper.queue)
            timer.setEventHandler { [weak self] in self?.drain() }
            timer.activate()
        }

        func read() {
            guard !isReading, !isPaused, !isStopped else { return }
            isReading = true
            from.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
                guard let self, !isStopped else { return }
                isReading = false
                if isComplete || error != nil, endsWithSender {
                    splice.end()
                    return
                }
                if let data, !data.isEmpty {
                    enqueue(data)
                }
                if isComplete || error != nil {
                    enqueue(nil)
                } else if queuedByteCount < Self.pauseByteCount {
                    read()
                } else {
                    isPaused = true
                }
            }
        }

        func becameWritable() {
            isWritable = true
            drain()
        }

        func stop() {
            isStopped = true
            timer.cancel()
            items.removeAll()
        }

        private func enqueue(_ data: Data?) {
            let now = DispatchTime.now().uptimeNanoseconds
            let due = max(max(now, notBefore) + splice.shaper.oneWay, lastDue)
            lastDue = due
            items.append((due, data))
            queuedByteCount += data?.count ?? 0
            arm()
        }

        private func arm() {
            guard isWritable, let first = items.first else { return }
            let at = max(first.due, splice.shaper.cutUntil)
            timer.schedule(deadline: DispatchTime(uptimeNanoseconds: at), leeway: .microseconds(50))
        }

        private func drain() {
            guard isWritable else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now >= splice.shaper.cutUntil else { return arm() }
            while let first = items.first, first.due <= now {
                items.removeFirst()
                guard let data = first.data else {
                    splice.end()
                    return
                }
                to.send(content: data, completion: .contentProcessed { [weak self] _ in
                    self?.sent(data.count)
                })
            }
            arm()
        }

        /// `to` took `count` bytes off this lane's hands.
        private func sent(_ count: Int) {
            queuedByteCount -= count
            if isPaused, queuedByteCount < Self.pauseByteCount / 2 {
                isPaused = false
                read()
            }
        }
    }
}
