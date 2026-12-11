import Darwin
import Dispatch
import XPC

/// IO-side host of the `ighostvtd` socket: dispatches peer frames, owns sessions/uploads/updater,
/// and pauses PTY reads when the proxy stops draining output.
final class IOHost {
    static let pauseAboveByteCount = 2 << 20
    static let resumeBelowByteCount = 256 * 1024

    private let queue = DispatchQueue(
        label: "wiki.qaq.ighostvt.io.control",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem,
    )
    private let channel: IOChannel
    private lazy var registry = SessionRegistry(queue: queue)
    /// Owned by the host (not a peer) so dropped links can resume mid-file.
    private(set) lazy var uploads = FileUploadStore(queue: queue)
    let updater = MacUpdater()
    private var peers: [UInt64: PeerSession] = [:]
    private var isOutputPaused = false

    init(descriptor: Int32) {
        channel = IOChannel(descriptor: descriptor, queue: queue)
    }

    func start() {
        channel.onFrame = { [weak self] header, payload in
            self?.handle(header, payload: payload)
        }
        channel.onClosed = {
            // Non-zero exit: EXIT_SUCCESS is reserved for clean `shutdown`.
            DaemonFileLog.log("proxy link closed, exiting")
            DaemonFileLog.flush()
            exit(EXIT_FAILURE)
        }
        channel.onPendingChange = { [weak self] pending in
            self?.updateOutputPause(pending: pending)
        }
        channel.activate()
        DaemonFileLog.log("io serving, uid \(getuid()) euid \(geteuid()), parent \(getppid())")
    }

    // MARK: - Toward the proxy

    func send(_ kind: IOWire.Kind, peer: UInt64, tag: UInt64, message: xpc_object_t) {
        if !channel.send(kind, peer: peer, tag: tag, object: message) {
            DaemonFileLog.log("peer \(peer): a \(kind) frame could not be encoded, dropped")
        }
    }

    func removePeer(_ peerID: UInt64) {
        peers.removeValue(forKey: peerID)?.invalidate()
    }

    func exitAfterShutdown() {
        DaemonFileLog.log("shutdown with nothing held, exiting")
        channel.flushBlocking()
        DaemonFileLog.flush()
        exit(EXIT_SUCCESS)
    }

    // MARK: - From the proxy

    private func handle(_ header: IOWire.Header, payload: UnsafeRawBufferPointer) {
        switch header.kind {
        case .request:
            guard let message = IOCodec.decode(payload) else {
                DaemonFileLog.log("peer \(header.peer): unreadable request, dropped")
                if header.tag != 0 {
                    send(.reply, peer: header.peer, tag: header.tag, message: XPCMessage.reply(.invalidRequest))
                }
                return
            }
            let peer = peers[header.peer] ?? makePeer(header.peer)
            peer.handle(message, tag: header.tag)
        case .peerGone:
            removePeer(header.peer)
            // Drop dead peer's queued output so it does not keep live sessions paused.
            let freed = channel.discardQueuedFrames(forPeer: header.peer)
            if freed > 0 {
                DaemonFileLog.log("peer \(header.peer) gone, \(freed) queued bytes for it dropped")
            }
        case .reply, .event:
            DaemonFileLog.log("proxy sent a \(header.kind) frame, ignored")
        }
    }

    private func makePeer(_ peerID: UInt64) -> PeerSession {
        let peer = PeerSession(peerID: peerID, queue: queue, registry: registry, host: self)
        peers[peerID] = peer
        return peer
    }

    private func updateOutputPause(pending: Int) {
        if !isOutputPaused, pending > Self.pauseAboveByteCount {
            isOutputPaused = true
            registry.setOutputPaused(true)
            DaemonFileLog.log("proxy not draining (\(pending) bytes queued), sessions paused")
        } else if isOutputPaused, pending < Self.resumeBelowByteCount {
            isOutputPaused = false
            registry.setOutputPaused(false)
            DaemonFileLog.log("proxy draining again, sessions resumed")
        }
    }
}
