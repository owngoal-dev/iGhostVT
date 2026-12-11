import Darwin
import Dispatch
import XPC

/// Supervises `ighostvtd-remote` while enabled, or on demand in `--dormant` mode so paired devices stay listable/removable while off.
final class RemoteSupervisor {
    static let executableName = "ighostvtd-remote"
    static let respawnDelay: DispatchTimeInterval = .seconds(2)

    private let queue: DispatchQueue
    let executablePath: String

    private var channel: IOChannel?
    private var childPID: pid_t = 0
    private var childIsDormant = false
    private var exitSource: DispatchSourceProcess?
    private var lastSpawn = DispatchTime(uptimeNanoseconds: 0)
    private var respawnScheduled = false
    private var pending: [UInt64: (xpc_object_t) -> Void] = [:]
    private var nextTag: UInt64 = 1

    init(queue: DispatchQueue, executablePath: String) {
        self.queue = queue
        self.executablePath = executablePath
    }

    private static let flag = FlagFile(
        macName: "ighostvtd.remote-access",
        devicePath: "/var/lib/ighostvt/remote-access",
        logPrefix: "remote access",
    )

    static var flagPath: String {
        flag.path
    }

    var isEnabled: Bool {
        Self.flag.isEnabled
    }

    var helperProcessID: pid_t {
        childPID
    }

    func startIfEnabled() {
        guard isEnabled else { return }
        DaemonFileLog.log("remote access is on, starting the helper")
        spawnOrRetry()
    }

    // MARK: - Requests

    func handle(_ message: xpc_object_t, completion: @escaping (xpc_object_t) -> Void) {
        let operation = iGhostVTOperation(rawValue: xpc_dictionary_get_uint64(message, iGhostVTWireKey.operation))
        if operation == .setRemoteAccess {
            let enabled = xpc_dictionary_get_bool(message, iGhostVTWireKey.enabled)
            let wasDormant = childIsDormant && channel != nil
            setEnabled(enabled)
            // Answer locally when turning off or replacing a dormant child whose state is stale.
            guard enabled, !wasDormant else { return completion(Self.offlineStatus(enabled: enabled)) }
            return forwardOrCompose(XPCMessage.request(.remoteStatus), completion: completion)
        }
        forwardOrCompose(message, completion: completion)
    }

    private func forwardOrCompose(_ message: xpc_object_t, completion: @escaping (xpc_object_t) -> Void) {
        if channel == nil, childPID == 0, !isEnabled {
            try? spawn(dormant: true)
        }
        guard let channel else {
            completion(Self.offlineStatus(enabled: isEnabled))
            return
        }
        let tag = nextTag
        nextTag &+= 1
        pending[tag] = completion
        if !channel.send(.request, peer: 0, tag: tag, object: message) {
            pending.removeValue(forKey: tag)
            completion(Self.offlineStatus(enabled: isEnabled))
        }
    }

    private static func offlineStatus(enabled: Bool) -> xpc_object_t {
        let reply = XPCMessage.reply(.success)
        xpc_dictionary_set_bool(reply, iGhostVTWireKey.enabled, enabled)
        xpc_dictionary_set_string(
            reply,
            iGhostVTWireKey.remoteState,
            (enabled ? RemoteAccessState.starting : RemoteAccessState.off).rawValue,
        )
        return reply
    }

    private func setEnabled(_ enabled: Bool) {
        Self.flag.setEnabled(enabled)
        if enabled {
            DaemonFileLog.log("remote access turned on")
            if channel == nil, childPID == 0 {
                spawnOrRetry()
            } else if childIsDormant {
                stop()
            }
        } else {
            DaemonFileLog.log("remote access turned off")
            stop()
        }
    }

    private func stop() {
        guard childPID > 0, channel != nil else { return }
        kill(childPID, SIGTERM)
    }

    // MARK: - The child

    private func spawnOrRetry() {
        do {
            try spawn()
        } catch {
            scheduleRespawn()
        }
    }

    private func spawn(dormant: Bool = false) throws {
        lastSpawn = .now()
        let (pid, parentEnd) = try ChildLauncher.spawnWithSocket(
            executablePath: executablePath,
            extraArguments: dormant ? [IOWire.dormantArgument] : [],
            logPrefix: "remote",
        )
        childPID = pid
        childIsDormant = dormant
        let channel = IOChannel(descriptor: parentEnd, queue: queue)
        channel.onFrame = { [weak self] header, payload in
            self?.handleFrame(header, payload: payload)
        }
        channel.onClosed = { [weak self] in
            self?.handleLinkClosed()
        }
        self.channel = channel
        channel.activate()

        let exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exitSource.setEventHandler { [weak self] in
            self?.reap()
        }
        self.exitSource = exitSource
        exitSource.activate()
        DaemonFileLog.log("remote helper spawned as pid \(pid)\(dormant ? ", dormant" : "")")
    }

    private func handleFrame(_ header: IOWire.Header, payload: UnsafeRawBufferPointer) {
        guard let object = IOCodec.decode(payload) else { return }
        switch header.kind {
        case .reply:
            pending.removeValue(forKey: header.tag)?(object)
        case .event:
            if let line = xpc_dictionary_get_string(object, iGhostVTWireKey.errorMessage) {
                DaemonFileLog.log("remote: \(String(cString: line))")
            }
        case .request, .peerGone:
            break
        }
    }

    private func handleLinkClosed() {
        channel = nil
        exitSource?.cancel()
        exitSource = nil
        let unanswered = pending
        pending.removeAll()
        for completion in unanswered.values {
            completion(Self.offlineStatus(enabled: isEnabled))
        }
        reap()
        if isEnabled {
            DaemonFileLog.log("remote helper gone, restarting")
            scheduleRespawn()
        } else {
            DaemonFileLog.log("remote helper stopped")
        }
    }

    /// Polled: link close and XNU's `NOTE_EXIT` can precede waitability, and respawn waits on `childPID == 0`.
    private func reap(attempt: Int = 0) {
        guard childPID > 0 else { return }
        var status: Int32 = 0
        if waitNoHang(childPID, status: &status) == 0 {
            channel?.close()
            let delay: DispatchTimeInterval = attempt < 100 ? .milliseconds(20) : .seconds(1)
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.reap(attempt: attempt + 1)
            }
            return
        }
        childPID = 0
        channel?.close()
        if isEnabled, channel == nil {
            scheduleRespawn()
        }
    }

    private func scheduleRespawn() {
        guard !respawnScheduled else { return }
        respawnScheduled = true
        let elapsed = DispatchTime.now().uptimeNanoseconds &- lastSpawn.uptimeNanoseconds
        let delay: DispatchTimeInterval = elapsed < 2_000_000_000 ? Self.respawnDelay : .milliseconds(0)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            respawnScheduled = false
            guard isEnabled, channel == nil, childPID == 0 else { return }
            spawnOrRetry()
        }
    }
}
