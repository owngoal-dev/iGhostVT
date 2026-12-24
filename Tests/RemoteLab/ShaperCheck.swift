import Foundation
import Network

// remote-lab shaper-check
//
// `Shaper` in front of a listener on loopback that counts what reaches it,
// no host needed. A client that gives up during a cut must leave nothing
// behind once the cut is over: a connection dialled during the cut never
// reaches the target (no orphan handshake taking one of the host's
// unauthenticated slots), and one made before it has nothing it sent
// during the cut delivered, and is closed at once.

/// What reached the target: connections, bytes, and when the last closed.
private final class CountingListener: @unchecked Sendable {
    private let queue = DispatchQueue(label: "remote-lab.shaper-check")
    private let listener: NWListener
    private var connections: [NWConnection] = []
    private var byteCount = 0
    private var closedAt: DispatchTime?
    private(set) var endpoint: NWEndpoint = .hostPort(host: "127.0.0.1", port: .any)

    init() {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: ListenerPort.free())
        listener = try! NWListener(using: parameters)
    }

    func start() {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                ready.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connections.append(connection)
            connection.start(queue: queue)
            receive(connection)
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        endpoint = .hostPort(host: "127.0.0.1", port: listener.port!)
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            byteCount += data?.count ?? 0
            if isComplete || error != nil {
                closedAt = .now()
                connection.cancel()
            } else {
                receive(connection)
            }
        }
    }

    var seen: (connections: Int, bytes: Int, closedAt: DispatchTime?) {
        queue.sync { (connections.count, byteCount, closedAt) }
    }

    func stop() {
        queue.sync {
            connections.forEach { $0.cancel() }
            listener.cancel()
        }
    }
}

/// A plain TCP client of the shaper: sends `bytes` once up, gives up when told.
private func client(of shaper: Shaper, sending bytes: String) -> NWConnection {
    let connection = NWConnection(to: shaper.endpoint, using: .tcp)
    connection.stateUpdateHandler = { state in
        if case .ready = state {
            connection.send(content: Data(bytes.utf8), completion: .contentProcessed { _ in })
        }
    }
    connection.start(queue: DispatchQueue(label: "remote-lab.shaper-check.client"))
    return connection
}

func runShaperCheck() -> Int32 {
    let verdict = Verdict()

    // Dialled during a cut, given up before it ends.
    do {
        let target = CountingListener()
        target.start()
        let shaper = Shaper(target: target.endpoint, roundTripMilliseconds: 0)
        guard shaper.start() else { fail("the shaper could not listen") }
        let back = shaper.cut(for: 3)
        let attempt = client(of: shaper, sending: "client hello")
        Thread.sleep(forTimeInterval: 1)
        attempt.cancel()
        Thread.sleep(until: Date().addingTimeInterval(milliseconds(.now(), back) / 1000 + 1.5))
        let seen = target.seen
        verdict.check(
            seen.connections == 0,
            "a connection given up during a cut never reaches the target (\(seen.connections) connection(s), \(seen.bytes) byte(s))",
        )
        target.stop()
    }

    // Connected before the cut, sends during it, given up before it ends.
    do {
        let target = CountingListener()
        target.start()
        let shaper = Shaper(target: target.endpoint, roundTripMilliseconds: 0)
        guard shaper.start() else { fail("the shaper could not listen") }
        let link = client(of: shaper, sending: "a")
        Thread.sleep(forTimeInterval: 0.5)
        let before = target.seen
        let back = shaper.cut(for: 3)
        link.send(content: Data("during the cut".utf8), completion: .contentProcessed { _ in })
        Thread.sleep(forTimeInterval: 1)
        link.cancel()
        Thread.sleep(until: Date().addingTimeInterval(milliseconds(.now(), back) / 1000 + 1.5))
        let seen = target.seen
        verdict.check(
            before.connections == 1 && before.bytes == 1,
            "a connection made before the cut gets through (\(before.bytes) byte(s))"
        )
        verdict.check(
            seen.bytes == 1,
            "nothing it sent during the cut is delivered once it is over (\(seen.bytes - 1) byte(s))"
        )
        let closedInCut = seen.closedAt.map { $0 < back } ?? false
        verdict.check(closedInCut, "the target sees it close while the cut lasts, not after")
        target.stop()
    }
    return verdict.finish()
}

private func milliseconds(_ start: DispatchTime, _ end: DispatchTime) -> Double {
    (Double(end.uptimeNanoseconds) - Double(start.uptimeNanoseconds)) / 1_000_000
}
