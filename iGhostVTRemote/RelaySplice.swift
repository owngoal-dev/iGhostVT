import Dispatch
import Foundation
import Network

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
