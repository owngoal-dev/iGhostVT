import Dispatch
import Foundation
@preconcurrency import XPC

enum DaemonEndpoint: Sendable, Equatable {
    case local
    case remote(hostID: String)

    var isRemote: Bool {
        if case .remote = self {
            return true
        }
        return false
    }

    var remoteHostID: String? {
        guard case let .remote(hostID) = self else { return nil }
        return hostID
    }

    var remoteHostName: String? {
        guard case let .remote(hostID) = self else { return nil }
        return PairedRemoteHostStore.host(id: hostID)?.displayName
    }

    /// `dialsReplacement`: the owner reconnects over `DaemonLink.takeReplacement()`,
    /// so a remote link whose network changes under it dials one while it
    /// asks the host whether the old connection still works.
    func makeLink(queue: DispatchQueue, dialsReplacement: Bool = false) -> DaemonLink? {
        switch self {
        case .local:
            XPCDaemonLink(queue: queue)
        case let .remote(hostID):
            RemoteDaemonLink(hostID: hostID, queue: queue, dialsReplacement: dialsReplacement)
        }
    }

    /// Runs a one-shot `hello` + `operation` request over a fresh link, or
    /// a session list over the host's spare (`RemoteSpareLinks`).
    func request<Value: Sendable>(
        _ operation: iGhostVTOperation,
        queueLabel: String = "\(AppEdition.identifierPrefix).client.request",
        timeout: TimeInterval = 6,
        configure: (xpc_object_t) -> Void = { _ in },
        onHelloFailure: (@Sendable (xpc_object_t) -> Value?)? = nil,
        decode: @escaping @Sendable (xpc_object_t) -> Value?,
        completion: @escaping @Sendable (Value?) -> Void,
    ) {
        let message = XPCWire.message(operation)
        configure(message)
        let box = XPCBox(message)
        // The session list goes over the host's spare, which is through
        // the hello already; over a link of its own too if the spare fails
        // it, or is slow enough to have died unnoticed.
        guard operation == .listSessions, let hostID = remoteHostID,
              let spare = RemoteSpareLinks.borrow(hostID: hostID)
        else {
            oneShot(
                box,
                queueLabel: queueLabel,
                timeout: timeout,
                onHelloFailure: onHelloFailure,
                decode: decode,
                completion: completion
            )
            return
        }
        let finished = FinishOnce<Value?>(completion)
        let asked = Date()
        let askAnew = FinishOnce<Void> {
            oneShot(
                box,
                queueLabel: queueLabel,
                timeout: timeout - Date().timeIntervalSince(asked),
                onHelloFailure: onHelloFailure,
                decode: decode,
            ) {
                finished.finish($0)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + RemoteSpareLinks.borrowLimit) {
            if !finished.isFinished {
                RemoteSpareLinks.discard(spare, hostID: hostID)
                askAnew.finish(())
            }
        }
        spare.send(box.object) { reply in
            if XPCWire.replyCode(of: reply) == .success {
                spare.noteReached()
                finished.finish(decode(reply))
            } else {
                askAnew.finish(())
            }
        }
    }

    private func oneShot<Value: Sendable>(
        _ box: XPCBox,
        queueLabel: String,
        timeout: TimeInterval,
        onHelloFailure: (@Sendable (xpc_object_t) -> Value?)?,
        decode: @escaping @Sendable (xpc_object_t) -> Value?,
        completion: @escaping @Sendable (Value?) -> Void,
    ) {
        let queue = DispatchQueue(label: queueLabel, qos: .userInitiated)
        let finished = FinishOnce<Value?>(completion)
        guard let link = makeLink(queue: queue) else {
            finished.finish(nil)
            return
        }
        link.activate { event in
            if case .lost = event, finished.finish(nil) {
                link.cancel()
            }
        }
        queue.asyncAfter(deadline: .now() + timeout) {
            if finished.finish(nil) {
                link.cancel()
            }
        }
        link.send(XPCWire.message(.hello)) { reply in
            guard XPCWire.replyCode(of: reply) == .success else {
                let fallback = onHelloFailure?(reply)
                link.cancel()
                finished.finish(fallback)
                return
            }
            link.send(box.object) { reply in
                let value = decode(reply)
                link.cancel()
                finished.finish(value)
            }
        }
    }

    func request<Value: Sendable>(
        _ operation: iGhostVTOperation,
        queueLabel: String = "\(AppEdition.identifierPrefix).client.request",
        timeout: TimeInterval = 6,
        configure: (xpc_object_t) -> Void = { _ in },
        onHelloFailure: (@Sendable (xpc_object_t) -> Value?)? = nil,
        decode: @escaping @Sendable (xpc_object_t) -> Value?,
    ) async -> Value? {
        await withCheckedContinuation { continuation in
            request(
                operation,
                queueLabel: queueLabel,
                timeout: timeout,
                configure: configure,
                onHelloFailure: onHelloFailure,
                decode: decode,
            ) { value in
                continuation.resume(returning: value)
            }
        }
    }
}

private final class FinishOnce<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var completion: (@Sendable (Value) -> Void)?

    init(_ completion: @escaping @Sendable (Value) -> Void) {
        self.completion = completion
    }

    @discardableResult
    func finish(_ value: Value) -> Bool {
        let completion = lock.withLock { () -> (@Sendable (Value) -> Void)? in
            defer { self.completion = nil }
            return self.completion
        }
        guard let completion else { return false }
        completion(value)
        return true
    }

    var isFinished: Bool {
        lock.withLock { completion == nil }
    }
}
