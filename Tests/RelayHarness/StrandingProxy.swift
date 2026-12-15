import Dispatch
import Foundation
import Network

/// A plain TCP forwarder on loopback whose connections can be cut on the
/// near side only: the far side stays open and silent, as a connection
/// does at a peer that has not noticed the other end is gone.
final class StrandingProxy {
    private(set) var port: UInt16 = 0
    private let upstream: NWEndpoint
    private let queue = DispatchQueue(label: "relay-harness.strand")
    private var listener: NWListener?
    /// In the order they came.
    private var carried: [(near: NWConnection, far: NWConnection)] = []
    /// Kept, so that no later connection takes the place of one cut.
    private var cut: [NWConnection] = []
    private var stranded: [NWConnection] = []

    init(to upstream: NWEndpoint) {
        self.upstream = upstream
        let parameters = DelayProxy.parameters()
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: ListenerPort.free())
        let listener = try! NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            if case .ready = state {
                self?.port = listener?.port?.rawValue ?? 0
                ready.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] near in
            self?.carry(near)
        }
        listener.start(queue: queue)
        self.listener = listener
        _ = ready.wait(timeout: .now() + 5)
    }

    private func carry(_ near: NWConnection) {
        let far = NWConnection(to: upstream, using: DelayProxy.parameters())
        carried.append((near, far))
        near.start(queue: queue)
        far.start(queue: queue)
        pump(from: near, to: far)
        pump(from: far, to: near)
    }

    private func pump(from source: NWConnection, to destination: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !cut.contains(where: { $0 === source }) else { return }
            if let data, !data.isEmpty {
                destination.send(content: data, completion: .idempotent)
            }
            if isComplete || error != nil {
                destination.cancel()
            } else {
                pump(from: source, to: destination)
            }
        }
    }

    /// Cuts the near side of every connection after the first `keeping`.
    func strand(keeping: Int) {
        queue.sync {
            for (near, far) in carried.dropFirst(keeping) {
                cut.append(near)
                stranded.append(far)
                near.forceCancel()
            }
            carried = Array(carried.prefix(keeping))
        }
    }

    /// Ends the far sides `strand` left open.
    func releaseStranded() {
        queue.sync {
            stranded.forEach { $0.forceCancel() }
            stranded.removeAll()
        }
    }

    func stop() {
        releaseStranded()
        queue.sync {
            listener?.cancel()
            for (near, far) in carried {
                near.forceCancel()
                far.forceCancel()
            }
            carried.removeAll()
            cut.removeAll()
        }
    }
}
