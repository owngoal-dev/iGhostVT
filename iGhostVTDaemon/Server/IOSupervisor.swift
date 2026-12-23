import Darwin
import Dispatch
import XPC

protocol IOPeer: AnyObject {
    var peerID: UInt64 { get }
    func deliver(event: xpc_object_t)
    /// Balanced suspend/resume: repeated calls are no-ops.
    func suspend()
    func resume()
    func cutConnection(reason: String)
}

/// Supervises `ighostvtd-io`, forwards XPC frames verbatim, enforces bidirectional memory backpressure
/// (keeping `ighostvtd` under its 6 MB jetsam cap), and drives idle exit.
final class IOSupervisor {
    static let pauseAboveByteCount = 1 << 20
    static let resumeBelowByteCount = 256 * 1024
    static let peerCongestionByteCount = 512 * 1024
    static let inputPauseAboveByteCount = 1 << 20
    static let inputResumeBelowByteCount = 256 * 1024
    /// Mutable for test harnesses.
    static var peerCongestionGrace: DispatchTimeInterval = .seconds(10)
    static let respawnDelay: DispatchTimeInterval = .seconds(2)
    /// Mutable for test harnesses.
    static var idleExitDelay: DispatchTimeInterval = .seconds(30)
    static let supervisorPeerID = IOWire.supervisorPeer
    /// Mutable for test harnesses.
    static var reloadTimeout: DispatchTimeInterval = .seconds(15)

    struct Kept {
        var descriptor: Int32
        var pid: pid_t

        var argument: String {
            "\(descriptor):\(pid)"
        }

        init(descriptor: Int32, pid: pid_t) {
            self.descriptor = descriptor
            self.pid = pid
        }

        init?(argument: String) {
            let parts = argument.split(separator: ":")
            guard parts.count == 2, let descriptor = Int32(parts[0]), let pid = pid_t(parts[1]),
                  descriptor > STDERR_FILENO, pid > 1
            else { return nil }
            self.init(descriptor: descriptor, pid: pid)
        }

        var isRunningChild: Bool {
            var status: Int32 = 0
            return waitNoHang(pid, status: &status) == 0
        }

        var holdsSocket: Bool {
            var link = stat()
            return fstat(descriptor, &link) == 0 && link.st_mode & S_IFMT == S_IFSOCK
        }
    }

    enum Reload {
        case kept(Kept)
        case refused(iGhostVTReplyCode)
        /// io never said: it may be either build. Still reloading until `abandonReload()`.
        case unanswered
    }

    private struct PendingReply {
        var peer: UInt64
        var completion: (xpc_object_t) -> Void
    }

    private let queue: DispatchQueue
    let executablePath: String
    private(set) var executableIdentity: ProcessImage.Identity?

    private var channel: IOChannel?
    private var childPID: pid_t = 0
    private var exitSource: DispatchSourceProcess?
    private var exitStatus: Int32?
    private var lastSpawn = DispatchTime(uptimeNanoseconds: 0)
    private var respawnScheduled = false
    private var shutdownRequested = false
    private var idleTimer: DispatchSourceTimer?
    private var reloadCompletion: ((Reload) -> Void)?
    private var reloadDeadline: DispatchWorkItem?
    private var reloadTag: UInt64 = 0
    /// Nothing may be sent to io while set.
    private(set) var isReloading = false
    /// Peers io still counts, told of only if it stays as it was.
    private var peersGoneInReload: [UInt64] = []

    private var peers: [UInt64: IOPeer] = [:]
    private var pending: [UInt64: PendingReply] = [:]
    private var nextTag: UInt64 = 1

    private var inFlight: [UInt64: Int] = [:]
    private var totalInFlight = 0
    private var congestionTimers: [UInt64: DispatchSourceTimer] = [:]
    private(set) var isInputPaused = false

    /// Overridable by test harnesses to observe clean shutdown exits.
    var onShutdownExit: () -> Void = {
        DaemonFileLog.flush()
        exit(EXIT_SUCCESS)
    }

    init(queue: DispatchQueue, executablePath: String) {
        self.queue = queue
        self.executablePath = executablePath
    }

    var isRunning: Bool {
        channel != nil
    }

    var childProcessID: pid_t {
        channel == nil ? 0 : childPID
    }

    func start() throws {
        try spawn()
    }

    func adopt(_ kept: Kept) throws {
        guard kept.isRunningChild, kept.holdsSocket else {
            if kept.holdsSocket {
                close(kept.descriptor)
            }
            throw iGhostVTDaemonError.transportFailure
        }
        defer { armIdleTimer() }
        lastSpawn = .now()
        attach(pid: kept.pid, link: kept.descriptor)
        DaemonFileLog.log("io kept as pid \(kept.pid) from \(executablePath)")
    }

    // MARK: - Peers

    func register(_ peer: IOPeer) {
        peers[peer.peerID] = peer
        if isInputPaused {
            peer.suspend()
        }
        idleTimer?.cancel()
        idleTimer = nil
        // Cancel pending idle exit if a peer arrives while io is shutting down.
        shutdownRequested = false
    }

    func peerGone(_ peerID: UInt64) {
        peers.removeValue(forKey: peerID)
        pending = pending.filter { $0.value.peer != peerID }
        if let bytes = inFlight.removeValue(forKey: peerID) {
            totalInFlight -= bytes
        }
        cancelCongestionTimer(for: peerID)
        if isReloading {
            peersGoneInReload.append(peerID)
        } else {
            channel?.send(.peerGone, peer: peerID, tag: 0, object: nil)
        }
        reconsiderReading()
        armIdleTimer()
    }

    // MARK: - Reload

    func reload(keeping requester: UInt64, completion: @escaping (Reload) -> Void) {
        guard channel != nil, !isReloading, reloadCompletion == nil else {
            return completion(.refused(.operationFailed))
        }
        idleTimer?.cancel()
        idleTimer = nil
        reloadCompletion = completion
        reloadTag = 0
        let ownPeer = SupervisorPeer()
        forward(from: ownPeer, message: XPCMessage.request(.hello), wantsReply: true) { _ in }
        reloadTag = forward(from: ownPeer, message: XPCMessage.request(.reloadHelpers), wantsReply: true) { [weak self] reply in
            let code = iGhostVTReplyCode(rawValue: xpc_dictionary_get_int64(reply, iGhostVTWireKey.code))
            self?.finishReload(code ?? .operationFailed)
        }
        guard reloadCompletion != nil else { return }
        isReloading = true
        // Cut behind the request, so io hands each session over as still its device's.
        for peer in Array(peers.values) where peer.peerID != requester {
            peer.cutConnection(reason: "the helpers are taking the installed binaries")
        }
        channel?.resumeReading()
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, reloadCompletion != nil else { return }
            DaemonFileLog.log("io did not answer the reload in time")
            finishReload(nil)
        }
        reloadDeadline = deadline
        queue.asyncAfter(deadline: .now() + Self.reloadTimeout, execute: deadline)
    }

    func holds(_ kept: Kept) -> Bool {
        channel?.descriptor == kept.descriptor && childPID == kept.pid && exitStatus == nil
    }

    func abandonReload(helperReloaded: Bool = true) {
        guard isReloading, reloadCompletion == nil else { return }
        if helperReloaded {
            executableIdentity = ProcessImage.Identity(path: executablePath)
        }
        endReload()
        cutEveryPeer(reason: "io may run the installed binary alone")
        armIdleTimer()
    }

    func discardReloaded(_ kept: Kept) {
        guard isReloading, reloadCompletion == nil else { return }
        isReloading = false
        peersGoneInReload.removeAll()
        cutEveryPeer(reason: "io took a binary that is not vouched for")
        guard holds(kept) else { return armIdleTimer() }
        channel?.close()
        kill(kept.pid, SIGKILL)
    }

    private func finishReload(_ code: iGhostVTReplyCode?) {
        guard let completion = reloadCompletion else { return }
        reloadCompletion = nil
        reloadDeadline?.cancel()
        reloadDeadline = nil
        pending.removeValue(forKey: reloadTag)
        reloadTag = 0
        guard let code else { return completion(.unanswered) }
        if code == .success, let channel {
            return completion(.kept(Kept(descriptor: channel.descriptor, pid: childPID)))
        }
        endReload()
        armIdleTimer()
        completion(.refused(code == .success ? .operationFailed : code))
    }

    private func endReload() {
        isReloading = false
        for peerID in peersGoneInReload + [Self.supervisorPeerID] {
            channel?.send(.peerGone, peer: peerID, tag: 0, object: nil)
        }
        peersGoneInReload.removeAll()
    }

    private func cutEveryPeer(reason: String) {
        for peer in Array(peers.values) {
            peer.cutConnection(reason: reason)
        }
    }

    private func armIdleTimer() {
        guard peers.isEmpty, idleTimer == nil, !isReloading else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.idleExitDelay)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            idleTimer?.cancel()
            idleTimer = nil
            requestIdleShutdown()
        }
        idleTimer = timer
        timer.activate()
    }

    private func requestIdleShutdown() {
        guard peers.isEmpty else { return }
        let ownPeer = SupervisorPeer()
        forward(from: ownPeer, message: XPCMessage.request(.hello), wantsReply: true) { _ in }
        forward(from: ownPeer, message: XPCMessage.request(.shutdown), wantsReply: true) { [weak self] reply in
            guard let self else { return }
            let code = xpc_dictionary_get_int64(reply, iGhostVTWireKey.code)
            guard code != iGhostVTReplyCode.success.rawValue else {
                DaemonFileLog.log("idle with nothing held, io is exiting")
                return
            }
            shutdownRequested = false
            if !isReloading {
                channel?.send(.peerGone, peer: Self.supervisorPeerID, tag: 0, object: nil)
            }
            armIdleTimer()
        }
    }

    @discardableResult
    func forward(
        from peer: IOPeer,
        message: xpc_object_t,
        wantsReply: Bool,
        completion: @escaping (xpc_object_t) -> Void,
    ) -> UInt64 {
        guard let channel, !isReloading else {
            if wantsReply {
                completion(XPCMessage.reply(.operationFailed, message: "The terminal helper is restarting. Try again."))
            }
            return 0
        }
        if xpc_dictionary_get_uint64(message, iGhostVTWireKey.operation) == iGhostVTOperation.shutdown.rawValue {
            shutdownRequested = true
        }
        var tag: UInt64 = 0
        if wantsReply {
            tag = nextTag
            nextTag &+= 1
            pending[tag] = PendingReply(peer: peer.peerID, completion: completion)
        }
        if !channel.send(.request, peer: peer.peerID, tag: tag, object: message), wantsReply {
            pending.removeValue(forKey: tag)
            completion(XPCMessage.reply(.invalidRequest, message: "Unable to reach the terminal helper. Try again."))
            return 0
        }
        return tag
    }

    // MARK: - Flow control

    func willSend(_ byteCount: Int, to peerID: UInt64) {
        let held = (inFlight[peerID] ?? 0) + byteCount
        inFlight[peerID] = held
        totalInFlight += byteCount
        if totalInFlight > Self.pauseAboveByteCount {
            channel?.suspendReading()
            // Arm every peer holding output so a sub-threshold stalled peer cannot lock the socket shut.
            for (id, bytes) in inFlight where bytes > 0 && congestionTimers[id] == nil {
                startCongestionTimer(for: id)
            }
        }
        if held >= Self.peerCongestionByteCount, congestionTimers[peerID] == nil {
            startCongestionTimer(for: peerID)
        }
    }

    func didSend(_ byteCount: Int, to peerID: UInt64) {
        guard let current = inFlight[peerID] else { return }
        let remaining = max(0, current - byteCount)
        inFlight[peerID] = remaining
        totalInFlight = max(0, totalInFlight - byteCount)
        reconsiderReading()
        if remaining == 0 || (remaining < Self.peerCongestionByteCount && channel?.isReadSuspended != true) {
            cancelCongestionTimer(for: peerID)
        } else if byteCount > 0 {
            // Reset deadline on progress so slow-draining relays are not cut mid-transfer.
            congestionTimers[peerID]?.schedule(deadline: .now() + Self.peerCongestionGrace)
        }
    }

    private func reconsiderReading() {
        if totalInFlight < Self.resumeBelowByteCount {
            channel?.resumeReading()
        }
    }

    private var inputPauseCount = 0
    private var lastInputPauseLog: UInt64 = 0

    private func updateInputPause(pending: Int) {
        if !isInputPaused, pending > Self.inputPauseAboveByteCount {
            isInputPaused = true
            for peer in peers.values {
                peer.suspend()
            }
            inputPauseCount += 1
            let now = DispatchTime.now().uptimeNanoseconds
            if now > lastInputPauseLog, now - lastInputPauseLog >= 5_000_000_000 {
                lastInputPauseLog = now
                DaemonFileLog.log(
                    "io not draining input (\(pending) bytes queued), peers suspended (\(inputPauseCount) time(s) since the last line)",
                )
                inputPauseCount = 0
            }
        } else if isInputPaused, pending < Self.inputResumeBelowByteCount {
            isInputPaused = false
            for peer in peers.values {
                peer.resume()
            }
        }
    }

    private func startCongestionTimer(for peerID: UInt64) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.peerCongestionGrace)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            cancelCongestionTimer(for: peerID)
            let held = inFlight[peerID] ?? 0
            peers[peerID]?.cutConnection(
                reason: "\(held) bytes of output not taken in \(Self.peerCongestionGrace.seconds)s",
            )
        }
        congestionTimers[peerID] = timer
        timer.activate()
    }

    private func cancelCongestionTimer(for peerID: UInt64) {
        congestionTimers.removeValue(forKey: peerID)?.cancel()
    }

    // MARK: - The child

    private func spawn() throws {
        defer { armIdleTimer() }
        // Record attempt time (not success) so repeated spawn failures still pace.
        lastSpawn = .now()
        let (pid, parentEnd) = try ChildLauncher.spawnWithSocket(executablePath: executablePath, logPrefix: "io")
        attach(pid: pid, link: parentEnd)
        DaemonFileLog.log("io spawned as pid \(pid) from \(executablePath)")
    }

    private func attach(pid: pid_t, link: Int32) {
        executableIdentity = ProcessImage.Identity(path: executablePath)
        childPID = pid
        exitStatus = nil
        let channel = IOChannel(descriptor: link, queue: queue)
        channel.onFrame = { [weak self] header, payload in
            self?.handleFrame(header, payload: payload)
        }
        channel.onClosed = { [weak self] in
            self?.handleLinkClosed()
        }
        channel.onPendingChange = { [weak self] pending in
            self?.updateInputPause(pending: pending)
        }
        self.channel = channel
        channel.activate()

        let exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exitSource.setEventHandler { [weak self] in
            self?.reapIfExited()
        }
        self.exitSource = exitSource
        exitSource.activate()
    }

    private func handleFrame(_ header: IOWire.Header, payload: UnsafeRawBufferPointer) {
        switch header.kind {
        case .reply:
            guard let entry = pending.removeValue(forKey: header.tag) else { return }
            let reply = IOCodec.decode(payload)
                ?? XPCMessage.reply(
                    .operationFailed,
                    message: "The terminal helper sent an unexpected response. Try again."
                )
            entry.completion(reply)
        case .event:
            guard let peer = peers[header.peer], let event = IOCodec.decode(payload) else { return }
            peer.deliver(event: event)
        case .request, .peerGone:
            DaemonFileLog.log("io sent a \(header.kind) frame, ignored")
        }
    }

    private func handleLinkClosed() {
        channel = nil
        exitSource?.cancel()
        exitSource = nil
        for timer in congestionTimers.values {
            timer.cancel()
        }
        congestionTimers.removeAll()
        inFlight.removeAll()
        totalInFlight = 0

        let unanswered = pending
        pending.removeAll()
        for entry in unanswered.values {
            entry.completion(XPCMessage.reply(.operationFailed, message: "The terminal helper restarted. Try again."))
        }
        for peer in Array(peers.values) {
            peer.cutConnection(reason: "io link closed")
        }
        peers.removeAll()
        isInputPaused = false
        pollExitStatus()
    }

    private func pollExitStatus(attempt: Int = 0) {
        reapIfExited()
        guard let exitStatus else {
            guard attempt < 100 else {
                DaemonFileLog.log("io pid \(childPID) closed its link but is not reapable; respawning anyway")
                scheduleRespawn()
                return
            }
            queue.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
                self?.pollExitStatus(attempt: attempt + 1)
            }
            return
        }
        if shutdownRequested, exitStatus == 0 {
            DaemonFileLog.log("io exited after shutdown, exiting")
            onShutdownExit()
            return
        }
        DaemonFileLog.log("io pid \(childPID) exited with status \(exitStatus), respawning")
        scheduleRespawn()
    }

    private func reapIfExited() {
        guard childPID > 0, exitStatus == nil else { return }
        var status: Int32 = 0
        let result = waitNoHang(childPID, status: &status)
        guard result != 0 else { return }
        exitStatus = decodeExitStatus(status, waitResult: result)
        channel?.close()
    }

    private func scheduleRespawn() {
        guard !respawnScheduled else { return }
        respawnScheduled = true
        let elapsed = DispatchTime.now().elapsedNanoseconds(since: lastSpawn)
        let delay: DispatchTimeInterval = elapsed < UInt64(Self.respawnDelay.nanoseconds)
            ? Self.respawnDelay
            : .milliseconds(0)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            respawnScheduled = false
            do {
                try spawn()
            } catch {
                scheduleRespawn()
            }
        }
    }
}

private final class SupervisorPeer: IOPeer {
    var peerID: UInt64 {
        IOSupervisor.supervisorPeerID
    }

    func deliver(event _: xpc_object_t) {}
    func suspend() {}
    func resume() {}
    func cutConnection(reason _: String) {}
}

private extension DispatchTimeInterval {
    var nanoseconds: Int {
        switch self {
        case let .seconds(value): value * 1_000_000_000
        case let .milliseconds(value): value * 1_000_000
        case let .microseconds(value): value * 1000
        case let .nanoseconds(value): value
        case .never: Int.max
        @unknown default: Int.max
        }
    }

    var seconds: Int {
        nanoseconds / 1_000_000_000
    }
}
