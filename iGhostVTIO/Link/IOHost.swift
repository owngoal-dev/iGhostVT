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
    private var handoff: HelperHandoff?
    private let executablePath = CommandLine.arguments[0]
    private static let updaterPatienceSeconds = 3

    init(descriptor: Int32, resuming handoff: HelperHandoff? = nil) {
        channel = IOChannel(descriptor: descriptor, queue: queue)
        self.handoff = handoff
    }

    func start() {
        queue.sync {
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
            let pendingHandoff = handoff
            handoff = nil
            if let pendingHandoff {
                registry.resume(pendingHandoff.sessions)
            }
            channel.activate()
            if let pendingHandoff, pendingHandoff.replyTag != 0 {
                send(
                    .reply,
                    peer: IOWire.supervisorPeer,
                    tag: pendingHandoff.replyTag,
                    message: XPCMessage.reply(.success)
                )
            }
        }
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

    /// Returns only on failure, with the reply to give.
    func reload(answering tag: UInt64) -> iGhostVTReplyCode {
        guard !updater.isBusy, updater.settles(withinSeconds: Self.updaterPatienceSeconds) else { return .sessionBusy }
        guard channel.byteCountReadPastFrame == 0 else {
            DaemonFileLog.log("reload: the proxy sent more after asking, so it gave up waiting; staying as is")
            return .operationFailed
        }
        let handoff = HelperHandoff(replyTag: tag, sessions: registry.handoff)
        guard let file = handoff.write() else {
            DaemonFileLog.log("reload: the sessions could not be written down, staying as is")
            return .operationFailed
        }
        guard channel.flushBlocking() else {
            close(file.descriptor)
            DaemonFileLog.log("reload: the proxy is not taking what was already sent to it, staying as is")
            return .operationFailed
        }
        uploads.cancelAll()
        DaemonFileLog.log("reload: taking \(executablePath) with \(handoff.sessions.count) session(s) held")
        DaemonFileLog.flush()
        let link = channel.descriptor
        let failure = ProcessImage.replace(
            executablePath: executablePath,
            arguments: [
                executablePath, IOWire.socketArgument, String(link),
                IOWire.resumeArgument, file.argument,
            ],
            keeping: [link, file.descriptor] + handoff.sessions.map(\.master),
        )
        close(file.descriptor)
        DaemonFileLog.log(
            "reload: \(executablePath) did not start (\(String(cString: strerror(failure)))), staying as is"
        )
        return .operationFailed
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
