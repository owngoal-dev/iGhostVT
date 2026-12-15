import Dispatch
import Foundation
import Network
@preconcurrency import XPC

@_silgen_name("xpc_connection_create_mach_service")
private func ighostvtCreateMachServiceConnection(
    _ name: UnsafePointer<CChar>,
    _ queue: DispatchQueue?,
    _ flags: UInt64,
) -> xpc_connection_t?

/// Daemon protocol link: local XPC or remote TLS (`ighostvtd-remote`).
/// Delivers all replies, events, and `.lost` on the link's queue; a dead link
/// answers pending replies with an empty dictionary (`operationFailed`).
protocol DaemonLink: AnyObject, Sendable {
    func activate(_ handler: @escaping @Sendable (DaemonLinkEvent) -> Void)
    func send(_ message: xpc_object_t)
    func send(_ message: xpc_object_t, reply: @escaping @Sendable (xpc_object_t) -> Void)
    /// Pauses delivery and exerts backpressure on the sender until resumed.
    /// Callable from any thread, including mid-delivery on the link's queue.
    func setReceivingPaused(_ paused: Bool)
    func cancel()
}

enum DaemonLinkEvent: @unchecked Sendable {
    case message(xpc_object_t)
    /// Link died unexpectedly (not emitted for `cancel()`).
    case lost
}

struct XPCBox: @unchecked Sendable {
    let object: xpc_object_t
    init(_ object: xpc_object_t) {
        self.object = object
    }
}

enum XPCWire {
    static func message(_ operation: iGhostVTOperation, sessionID: UInt64? = nil) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.operation, operation.rawValue)
        if let sessionID {
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
        }
        return message
    }

    static func validReplyCode(of reply: xpc_object_t) -> iGhostVTReplyCode? {
        guard xpc_get_type(reply) == iGhostVTXPC.typeDictionary,
              xpc_dictionary_get_uint64(reply, iGhostVTWireKey.version) == iGhostVTProtocol.version
        else { return nil }
        return iGhostVTReplyCode(rawValue: xpc_dictionary_get_int64(reply, iGhostVTWireKey.code))
    }

    static func replyCode(of reply: xpc_object_t) -> iGhostVTReplyCode {
        validReplyCode(of: reply) ?? .operationFailed
    }

    static func string(_ key: String, in dictionary: xpc_object_t) -> String? {
        withExtendedLifetime(dictionary) {
            guard xpc_get_type(dictionary) == iGhostVTXPC.typeDictionary,
                  let value = xpc_dictionary_get_string(dictionary, key)
            else { return nil }
            return String(cString: value)
        }
    }

    static func data(_ key: String, in dictionary: xpc_object_t) -> Data? {
        withExtendedLifetime(dictionary) {
            guard xpc_get_type(dictionary) == iGhostVTXPC.typeDictionary else { return nil }
            var count = 0
            guard let bytes = xpc_dictionary_get_data(dictionary, key, &count),
                  count <= iGhostVTProtocol.maximumMessageDataByteCount
            else { return nil }
            return Data(bytes: bytes, count: count)
        }
    }

    static func setData<B: ContiguousBytes>(_ value: B, _ key: String, in dictionary: xpc_object_t) {
        value.withUnsafeBytes { buffer in
            // Non-null sentinel required by XPC when storing a 0-byte value.
            xpc_dictionary_set_data(
                dictionary,
                key,
                buffer.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!,
                buffer.count,
            )
        }
    }
}

enum DaemonEndpoint: Sendable, Equatable {
    case local
    case remote(hostID: String)

    var isRemote: Bool {
        if case .remote = self {
            return true
        }
        return false
    }

    var remoteHostName: String? {
        guard case let .remote(hostID) = self else { return nil }
        return PairedRemoteHostStore.host(id: hostID)?.displayName
    }

    func makeLink(queue: DispatchQueue) -> DaemonLink? {
        switch self {
        case .local:
            XPCDaemonLink(queue: queue)
        case let .remote(hostID):
            RemoteDaemonLink(hostID: hostID, queue: queue)
        }
    }

    /// Runs a one-shot `hello` + `operation` request over a fresh link.
    func request<Value: Sendable>(
        _ operation: iGhostVTOperation,
        queueLabel: String = "wiki.qaq.ighostvt.client.request",
        timeout: TimeInterval = 6,
        configure: (xpc_object_t) -> Void = { _ in },
        onHelloFailure: (@Sendable (xpc_object_t) -> Value?)? = nil,
        decode: @escaping @Sendable (xpc_object_t) -> Value?,
        completion: @escaping @Sendable (Value?) -> Void,
    ) {
        let message = XPCWire.message(operation)
        configure(message)
        let box = XPCBox(message)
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
        queueLabel: String = "wiki.qaq.ighostvt.client.request",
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
}

// MARK: - Local

final class XPCDaemonLink: DaemonLink, @unchecked Sendable {
    private let connection: xpc_connection_t
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var isCancelled = false
    private var isActivated = false
    /// Must be resumed before cancel: libxpc aborts if a suspended connection is released.
    private var isSuspended = false

    init?(queue: DispatchQueue) {
        // Ghost Remote has no local daemon.
        guard !AppEdition.isRemoteOnly,
              let connection = iGhostVTProtocol.serviceName.withCString({
            ighostvtCreateMachServiceConnection($0, queue, 0)
        }) else { return nil }
        self.connection = connection
        self.queue = queue
    }

    func activate(_ handler: @escaping @Sendable (DaemonLinkEvent) -> Void) {
        xpc_connection_set_event_handler(connection) { [weak self] event in
            autoreleasepool {
                if xpc_get_type(event) == iGhostVTXPC.typeError {
                    guard let self, !self.lock.withLock({ self.isCancelled }) else { return }
                    handler(.lost)
                } else {
                    handler(.message(event))
                }
            }
        }
        xpc_connection_activate(connection)
        lock.withLock { isActivated = true }
    }

    func send(_ message: xpc_object_t) {
        xpc_connection_send_message(connection, message)
    }

    func send(_ message: xpc_object_t, reply: @escaping @Sendable (xpc_object_t) -> Void) {
        xpc_connection_send_message_with_reply(connection, message, queue, reply)
    }

    func setReceivingPaused(_ paused: Bool) {
        lock.withLock {
            guard isActivated, !isCancelled, paused != isSuspended else { return }
            isSuspended = paused
            if paused {
                xpc_connection_suspend(connection)
            } else {
                xpc_connection_resume(connection)
            }
        }
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            if isSuspended {
                isSuspended = false
                xpc_connection_resume(connection)
            }
        }
        xpc_connection_cancel(connection)
    }
}

// MARK: - Remote

/// Framed TLS-PSK link to a paired device's `ighostvtd-remote`, racing direct and relay paths.
final class RemoteDaemonLink: DaemonLink, @unchecked Sendable {
    private let hostID: String
    private let host: PairedRemoteHost
    private let queue: DispatchQueue
    private var frames: RemoteFrameConnection?
    private var isViaRelay = false
    private var handler: (@Sendable (DaemonLinkEvent) -> Void)?
    private var pendingReplies: [UInt64: @Sendable (xpc_object_t) -> Void] = [:]
    private var nextTag: UInt64 = 1
    private var queuedBeforeReady: [(tag: UInt64, message: xpc_object_t)] = []
    private var isReady = false
    private var isFinished = false
    /// Known version mismatch: skip dialling and synthesize the hello refusal locally.
    private var refusedVersion: String?

    private enum Path {
        case direct(NWEndpoint)
        case relay(RelayConfiguration)

        var isRelay: Bool {
            if case .relay = self {
                return true
            }
            return false
        }
    }

    private var lastHeard = Date()
    /// Tracked alongside `lastHeard`: the host drops a silent relayed client even during one-way downloads.
    private var lastSent = Date()
    private var pathObserver: NSObjectProtocol?

    private var attempts: [RemoteFrameConnection] = []
    private var untried: [(path: Path, delay: TimeInterval)] = []
    private var launchGeneration = 0

    /// Confined to `queue`.
    private var isReceivingPaused = false
    /// Identifies `queue` so mid-delivery pauses apply synchronously before the next frame.
    private let queueKey = DispatchSpecificKey<Void>()

    init?(hostID: String, queue: DispatchQueue) {
        guard let host = PairedRemoteHostStore.host(id: hostID) else { return nil }
        self.hostID = hostID
        self.host = host
        self.queue = queue
        queue.setSpecific(key: queueKey, value: ())
    }

    func setReceivingPaused(_ paused: Bool) {
        let apply = { [self] in
            isReceivingPaused = paused
            frames?.setReceivingPaused(paused)
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            apply()
        } else {
            queue.async(execute: apply)
        }
    }

    func activate(_ handler: @escaping @Sendable (DaemonLinkEvent) -> Void) {
        queue.async { [self] in
            self.handler = handler
            if let theirs = RemoteHostDirectory.mismatchedVersion(ofHostID: hostID) {
                AppLog.info(.transport, "remote host \(hostID) runs iGhostVT \(theirs), not \(RemoteAccess.appVersion)")
                refusedVersion = theirs
                return
            }
            untried = Self.plan(hostID: hostID, host: host)
            guard !untried.isEmpty else {
                AppLog.warning(.transport, "remote host \(hostID) has no known address and no relay")
                finish(lost: true)
                return
            }
            launchNext()
        }
    }

    /// Orders candidate paths and stagger delays. Relay leads only when direct failed recently and Bonjour does not see the host.
    private static func plan(hostID: String, host: PairedRemoteHost) -> [(path: Path, delay: TimeInterval)] {
        #if DEBUG
            if UserDefaults.standard.bool(forKey: "RemoteLab.relayOnly") {
                return RelayConfigurationStore.current.map { [(.relay($0), 0)] } ?? []
            }
        #endif
        let bonjour = RemoteHostDirectory.endpoint(forHostID: hostID)
        var paths: [(path: Path, delay: TimeInterval)] = []
        if let direct = bonjour ?? host.lastEndpoint {
            paths.append((.direct(direct), 0))
        }
        if let relay = RelayConfigurationStore.current {
            paths.append((.relay(relay), paths.isEmpty ? 0 : (bonjour != nil ? 1 : 0.3)))
        }
        if bonjour == nil, paths.count == 2, RemotePathMemory.directFailedRecently(forHostID: hostID) {
            paths = [(paths[1].path, 0), (paths[0].path, 1)]
        }
        return paths
    }

    private func launchNext() {
        guard !isFinished, frames == nil, !untried.isEmpty else { return }
        let (path, _) = untried.removeFirst()
        launchGeneration += 1
        let frames = RemoteFrameConnection(connection: makeConnection(path), queue: queue)
        // The hello offers it (`transmit`); the host compresses nothing
        // before it has checked the proof that comes with the offer.
        frames.acceptsCompressedInput = true
        frames.onReady = { [weak self, weak frames] in
            guard let self, let frames else { return }
            won(frames, path: path)
        }
        frames.onFrame = { [weak self] header, object in self?.received(header, object) }
        frames.onClosed = { [weak self, weak frames] reason in
            guard let self, let frames else { return }
            attemptClosed(frames, path: path, reason: reason)
        }
        attempts.append(frames)
        frames.start()
        guard let next = untried.first else { return }
        let generation = launchGeneration
        queue.asyncAfter(deadline: .now() + next.delay) { [weak self] in
            guard let self, generation == launchGeneration else { return }
            launchNext()
        }
    }

    private func makeConnection(_ path: Path) -> NWConnection {
        let parameters = RemoteTLS.parameters(
            keys: [RemoteTLS.Key(identity: Data(host.deviceID.utf8), secret: host.deviceKey)],
            serverName: hostID,
        )
        switch path {
        case let .direct(endpoint):
            RemoteNetwork.keepOnLocalNetwork(parameters, to: endpoint)
            return NWConnection(to: endpoint, using: parameters)
        case let .relay(configuration):
            return NWConnection(to: configuration.endpoint, using: parameters)
        }
    }

    private func won(_ winner: RemoteFrameConnection, path: Path) {
        guard frames == nil, !isFinished else { return }
        frames = winner
        isViaRelay = path.isRelay
        if isReceivingPaused {
            winner.setReceivingPaused(true)
        }
        untried.removeAll()
        for attempt in attempts where attempt !== winner {
            attempt.onClosed = nil
            attempt.onFrame = nil
            attempt.close(reason: "another path answered first")
        }
        attempts.removeAll()
        if !path.isRelay {
            RemotePathMemory.noteDirectAnswered(forHostID: hostID)
        }
        AppLog.info(.transport, "remote link to \(host.name) \(path.isRelay ? "through the relay" : "direct")")
        ready()
        lastHeard = Date()
        heartbeat()
        pathObserver = NotificationCenter.default.addObserver(
            forName: NetworkPathWatcher.pathDidChange,
            object: nil,
            queue: nil,
        ) { [weak self] note in
            let isSatisfied = note.userInfo?[NetworkPathWatcher.isSatisfiedKey] as? Bool ?? true
            guard let link = self else { return }
            link.queue.async { [weak link] in link?.networkChanged(isSatisfied: isSatisfied) }
        }
    }

    private func attemptClosed(_ attempt: RemoteFrameConnection, path: Path, reason: String) {
        if attempt === frames {
            AppLog.info(.transport, "remote link to \(host.name) closed: \(reason)")
            finish(lost: true)
            return
        }
        attempts.removeAll { $0 === attempt }
        AppLog.info(.transport, "remote link to \(host.name) \(path.isRelay ? "through the relay" : "direct") failed: \(reason)")
        // Only an organic direct failure counts; race losers have `onClosed` cleared.
        if !path.isRelay {
            RemotePathMemory.noteDirectFailed(forHostID: hostID)
        }
        guard frames == nil else { return }
        if !untried.isEmpty {
            if attempts.isEmpty {
                launchNext()
            }
        } else if attempts.isEmpty {
            finish(lost: true)
        }
    }

    func send(_ message: xpc_object_t) {
        queue.async { [self] in
            enqueue(message, tag: 0)
        }
    }

    func send(_ message: xpc_object_t, reply: @escaping @Sendable (xpc_object_t) -> Void) {
        queue.async { [self] in
            if let refusedVersion {
                reply(Self.versionRefusal(theirs: refusedVersion))
                return
            }
            guard !isFinished else {
                reply(xpc_dictionary_create(nil, nil, 0))
                return
            }
            let tag = nextTag
            nextTag &+= 1
            if xpc_dictionary_get_uint64(message, iGhostVTWireKey.operation) == iGhostVTOperation.hello.rawValue {
                // Every link says hello — a tab's, a menu's, an update's —
                // and its answer says what the host runs.
                let hostID = hostID
                pendingReplies[tag] = { answer in
                    RemoteHostVersions.note(answer, fromHostID: hostID)
                    reply(answer)
                }
            } else {
                pendingReplies[tag] = reply
            }
            enqueue(message, tag: tag)
        }
    }

    /// What a host of another version answers a hello with.
    private static func versionRefusal(theirs: String) -> xpc_object_t {
        let reply = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(reply, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_int64(reply, iGhostVTWireKey.code, iGhostVTReplyCode.unsupportedVersion.rawValue)
        xpc_dictionary_set_string(reply, iGhostVTWireKey.appVersion, theirs)
        return reply
    }

    func cancel() {
        queue.async { [self] in
            finish(lost: false)
        }
    }

    private func enqueue(_ message: xpc_object_t, tag: UInt64) {
        guard !isFinished, refusedVersion == nil else { return }
        guard isReady, let frames else {
            queuedBeforeReady.append((tag, message))
            return
        }
        transmit(message, tag: tag, over: frames)
    }

    private func ready() {
        guard let frames else { return }
        isReady = true
        PairedRemoteHostStore.noteReached(frames.connection, forHostID: hostID, viaRelay: isViaRelay)
        let queued = queuedBeforeReady
        queuedBeforeReady.removeAll()
        for item in queued {
            transmit(item.message, tag: item.tag, over: frames)
        }
    }

    private func transmit(_ message: xpc_object_t, tag: UInt64, over frames: RemoteFrameConnection) {
        lastSent = Date()
        if xpc_dictionary_get_uint64(message, iGhostVTWireKey.operation) == iGhostVTOperation.hello.rawValue {
            guard let exporter = RemoteTLS.exporterSecret(of: frames.connection) else {
                frames.close(reason: "no exporter secret")
                return
            }
            let proof = RemoteDeviceProof.make(key: host.deviceKey, exporterSecret: exporter, deviceID: host.deviceID)
            xpc_dictionary_set_string(message, iGhostVTWireKey.deviceID, host.deviceID)
            xpc_dictionary_set_string(message, iGhostVTWireKey.deviceName, RemoteDeviceIdentity.deviceName)
            xpc_dictionary_set_string(message, iGhostVTWireKey.appVersion, RemoteAccess.wireVersion)
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.received, 0)
            RemoteFrameCompression.offer(in: message)
            XPCWire.setData(proof, iGhostVTWireKey.confirmation, in: message)
        }
        if !frames.send(.request, tag: tag, object: message), tag != 0 {
            pendingReplies.removeValue(forKey: tag)?(xpc_dictionary_create(nil, nil, 0))
        }
    }

    /// Pings links quiet in either direction and drops links silent past `linkReplyLimit`.
    private func heartbeat() {
        queue.asyncAfter(deadline: .now() + RemoteAccess.linkPingInterval / 3) { [weak self] in
            guard let self, !isFinished, let frames else { return }
            let quiet = Date().timeIntervalSince(lastHeard)
            if quiet > RemoteAccess.linkReplyLimit {
                AppLog.info(.transport, "remote link to \(host.name): nothing from the host in \(Int(quiet)) s")
                finish(lost: true)
                return
            }
            let silent = Date().timeIntervalSince(lastSent)
            if quiet > RemoteAccess.linkPingInterval || silent > RemoteAccess.linkPingInterval, isReady {
                ping(over: frames)
            }
            heartbeat()
        }
    }

    /// Probes the host immediately on network transitions rather than waiting out TCP timeouts.
    private func networkChanged(isSatisfied: Bool) {
        guard !isFinished, isReady, let frames else { return }
        guard isSatisfied else {
            AppLog.info(.transport, "remote link to \(host.name): the network went away")
            finish(lost: true)
            return
        }
        let asked = Date()
        ping(over: frames)
        queue.asyncAfter(deadline: .now() + RemoteAccess.pathChangeReplyLimit) { [weak self] in
            guard let self, !isFinished, self.frames === frames, lastHeard < asked else { return }
            AppLog.info(.transport, "remote link to \(host.name): no answer after the network changed")
            finish(lost: true)
        }
    }

    private func ping(over frames: RemoteFrameConnection) {
        let ping = XPCWire.message(.ping)
        let tag = nextTag
        nextTag &+= 1
        pendingReplies[tag] = { _ in }
        transmit(ping, tag: tag, over: frames)
    }

    private func received(_ header: IOWire.Header, _ object: xpc_object_t) {
        lastHeard = Date()
        frames?.acknowledgeReceived()
        switch header.kind {
        case .reply:
            pendingReplies.removeValue(forKey: header.tag)?(object)
        case .event:
            handler?(.message(object))
        case .request, .peerGone:
            break
        }
    }

    private func finish(lost: Bool) {
        guard !isFinished else { return }
        isFinished = true
        if let pathObserver {
            NotificationCenter.default.removeObserver(pathObserver)
            self.pathObserver = nil
        }
        untried.removeAll()
        for attempt in attempts where attempt !== frames {
            attempt.onClosed = nil
            attempt.close(reason: "link finished")
        }
        attempts.removeAll()
        // A cancel lets the last frames leave first: the owner's close or
        // detach was sent just before it.
        if lost {
            frames?.close(reason: "lost")
        } else {
            frames?.onClosed = nil
            frames?.closeWhenFlushed()
        }
        frames = nil
        queuedBeforeReady.removeAll()
        let unanswered = pendingReplies
        pendingReplies.removeAll()
        for reply in unanswered.values {
            reply(xpc_dictionary_create(nil, nil, 0))
        }
        let handler = handler
        self.handler = nil
        if lost {
            handler?(.lost)
        }
    }
}

/// Tracks recent direct-path failures (5 min TTL) so subsequent connects try the relay first.
/// Only direct failures set it and direct wins clear it, avoiding sticky relay lock-in.
enum RemotePathMemory {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var directFailures: [String: Date] = [:]
    private static let lifetime: TimeInterval = 300

    static func noteDirectFailed(forHostID id: String) {
        lock.withLock { directFailures[id] = Date() }
    }

    static func noteDirectAnswered(forHostID id: String) {
        lock.withLock { _ = directFailures.removeValue(forKey: id) }
    }

    static func directFailedRecently(forHostID id: String) -> Bool {
        lock.withLock {
            guard let failed = directFailures[id] else { return false }
            return Date().timeIntervalSince(failed) < lifetime
        }
    }
}
