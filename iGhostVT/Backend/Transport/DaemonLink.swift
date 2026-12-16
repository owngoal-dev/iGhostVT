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
    /// Called from the `.lost` handler, on the link's queue: a connection to
    /// the same device the link dialled before it gave up (see
    /// `DaemonEndpoint.makeLink(queue:dialsReplacement:)`), not activated
    /// yet and now the caller's to activate or cancel; nil if there is none.
    func takeReplacement() -> DaemonLink?
    /// Tab links: `moveOver` is called on the link's queue when a better
    /// connection to the same host is through — direct, where this link is
    /// relayed or on an expensive network — and waits in
    /// `takeReplacement()`; one the owner leaves there is closed unused.
    func offerBetterConnections(_ moveOver: @escaping @Sendable () -> Void)
    /// Read on the link's queue: false once it has failed or been cancelled.
    var isLive: Bool { get }
    /// Read on the link's queue: whether an attach went out on a connection
    /// this link has since let go, unanswered. It may still reach the host,
    /// and take the session from this link.
    var leftAttachBehind: Bool { get }
}

extension DaemonLink {
    func takeReplacement() -> DaemonLink? {
        nil
    }

    func offerBetterConnections(_: @escaping @Sendable () -> Void) {}

    var isLive: Bool {
        true
    }

    var leftAttachBehind: Bool {
        false
    }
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
        // The session list goes over the host's spare, which is through
        // the hello already; over a link of its own too if the spare fails
        // it, or is slow enough to have died unnoticed.
        guard operation == .listSessions, let hostID = remoteHostID,
              let spare = RemoteSpareLinks.borrow(hostID: hostID)
        else {
            oneShot(box, queueLabel: queueLabel, timeout: timeout, onHelloFailure: onHelloFailure, decode: decode, completion: completion)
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

    var isFinished: Bool {
        lock.withLock { completion == nil }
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
    /// The path `frames` took; nil until one is chosen.
    private var path: Path?
    private var isViaRelay: Bool {
        path?.isRelay == true
    }
    private var handler: (@Sendable (DaemonLinkEvent) -> Void)?
    private var pendingReplies: [UInt64: @Sendable (xpc_object_t) -> Void] = [:]
    private var nextTag: UInt64 = 1
    /// What the owner sent before a path was chosen, the hello first. It
    /// goes out on the first candidate (`candidates`) and again on another
    /// that is chosen instead. The host may have acted on the first copy, so
    /// an owner sends nothing ahead of the hello's answer that must not
    /// happen twice: today only an attach, which the same device takes over
    /// from itself.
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

    /// Every connection dialled and not yet closed or chosen.
    private var attempts: [RemoteFrameConnection] = []
    private var untried: [(path: Path, delay: TimeInterval)] = []
    private var launchGeneration = 0
    /// Through TLS, and not chosen until the host's first frame
    /// (`commit`): something at the address may close once TLS is through,
    /// before answering, while another path would have; and TLS can say
    /// ready before the host has shown it holds the key (False Start,
    /// `RemoteTLS`).
    private final class Candidate {
        let frames: RemoteFrameConnection
        let path: Path
        /// How much of `queuedBeforeReady` went out on it.
        var sentCount = 0

        init(frames: RemoteFrameConnection, path: Path) {
            self.frames = frames
            self.path = path
        }
    }

    /// In the order they got through. The first is sent all the owner
    /// sends. The others are sent nothing until `othersAskedAt`, and then the
    /// hello alone: the host may be slow, not gone, so whichever answers
    /// first is chosen, and gets the rest then.
    private var candidates: [Candidate] = []
    private var othersAskedAt = DispatchTime.now()
    /// How long the first candidate has the host to itself: a round trip,
    /// and a lost packet or two. With False Start anything that sends a
    /// ServerHello can be one.
    private static let firstCandidateLimit: TimeInterval = 2
    private(set) var leftAttachBehind = false
    /// How long any candidate has to answer: as long as a chosen connection
    /// may go unheard (`heartbeat`). Settable for tests.
    nonisolated(unsafe) static var candidateAnswerLimit = RemoteAccess.linkReplyLimit
    /// What a hello's proof is bound to. Settable for tests.
    nonisolated(unsafe) static var exporterSecret: (NWConnection) -> Data? = RemoteTLS.exporterSecret(of:)
    private static let falseStartLock = NSLock()
    private nonisolated(unsafe) static var storedFalseStarts = true
    /// Whether this process's links False Start: until one finds TLS without
    /// a secret under it, and gets through without it (`redial`).
    static var falseStarts: Bool {
        get { falseStartLock.withLock { storedFalseStarts } }
        set { falseStartLock.withLock { storedFalseStarts = newValue } }
    }
    /// The network the paths were planned on (`RemotePathMemory`), and
    /// what is learned of direct there is noted against.
    private var network: String?
    /// The attempt at the host's last known address, while it races: what
    /// `RemotePathMemory` is about. Where Bonjour sees the host is dialled
    /// instead of it, and says nothing of it.
    private weak var directAttempt: RemoteFrameConnection?
    private var directDialledAt = DispatchTime.now()
    /// The relay was dialled with direct (`plan`), or before its redial
    /// (`redial`): direct had no head start.
    private var isRelayLed = false
    /// Direct was still racing when the relay got through despite its head
    /// start: as good as failed, if the relay then answers. Without one it
    /// may only be the slower path.
    private var isDirectBeaten = false

    /// Confined to `queue`.
    private var isReceivingPaused = false
    /// Identifies `queue` so mid-delivery pauses apply synchronously before the next frame.
    private let queueKey = DispatchSpecificKey<Void>()

    // Network changes (`doubt`). All confined to `queue`.

    /// The owner reconnects over `takeReplacement()`.
    private let dialsReplacement: Bool
    /// The connection says reads and writes can succeed
    /// (`NWConnection.viabilityUpdateHandler`).
    private var isViable = true
    private var connectionPath: NWPath?
    private var doubt: LinkDoubt?
    private var doubtGeneration = 0
    private var lookGeneration = 0
    /// Dialled while `doubt` stands; the owner takes it when this link is lost.
    private var replacement: RemoteDaemonLink?
    private var isReplacementReady = false
    /// The last replacement failed on this network; another network event
    /// allows the next.
    private var replacementFailed = false
    /// A replacement not taken yet: dialled, not watched (no heartbeat, no
    /// pings — the host would refuse a first frame that is not a hello).
    private var isStandingBy = false
    /// Set on a replacement while it stands by: told once when it is ready
    /// (true) or gone (false).
    private var standbyObserver: ((Bool) -> Void)?
    /// A spare's (`makeSpare`): its connection, and the host's answer to
    /// the hello it said there, which answers its owner's in turn. Nil once
    /// that connection closed, or the owner was offered what a spare may
    /// have missed (`offerBetterConnections`).
    private var spare: (frames: RemoteFrameConnection, helloReply: xpc_object_t)?
    /// What a spare its owner has taken gets before another path is dialled
    /// beside it.
    private static let spareHeadStart: TimeInterval = 0.3
    private var isHeartbeating = false

    // Moving to a better connection (`offerBetterConnections`). All
    // confined to `queue`.

    /// The owner's: told when a better connection stands by in `replacement`.
    private var betterConnectionOffer: (@Sendable () -> Void)?
    /// `replacement` was dialled to move to, not to recover.
    private var isReplacementAnUpgrade = false
    /// Why a better connection may be there now; tried once nothing else is
    /// under way (`considerUpgrade`).
    private var upgradeReason: String?
    /// When the last try to move got as far as an answer — through, or
    /// not in time. One dropped because the network changed under it does
    /// not count.
    private var lastUpgradeTry: Date?
    private var upgradeGeneration = 0
    private var directObserver: NSObjectProtocol?
    /// Set on a link dialled to move to: it dials only this direct endpoint,
    /// and a failure leaves `RemotePathMemory` alone — the link it would
    /// replace works.
    private var pinnedDirect: NWEndpoint?

    /// How long a direct connection dialled to move to has to get through.
    private static let upgradeAnswerLimit: TimeInterval = 3
    /// Between tries to move. Settable for tests.
    nonisolated(unsafe) static var upgradeInterval: TimeInterval = 30

    init?(hostID: String, queue: DispatchQueue, dialsReplacement: Bool = false) {
        guard let host = PairedRemoteHostStore.host(id: hostID) else { return nil }
        self.hostID = hostID
        self.host = host
        self.queue = queue
        self.dialsReplacement = dialsReplacement
        queue.setSpecific(key: queueKey, value: ())
    }

    func setReceivingPaused(_ paused: Bool) {
        let apply = { [self] in
            isReceivingPaused = paused
            frames?.setReceivingPaused(paused)
            for candidate in candidates {
                candidate.frames.setReceivingPaused(paused)
            }
            // Nothing was read meanwhile, an answer included.
            if !paused, !candidates.isEmpty {
                favorFirstCandidate()
            }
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
            guard isStandingBy else {
                dial()
                return
            }
            // Dialled ahead by the link this one replaces: carry on from
            // wherever the race is. One that failed meanwhile answers the
            // owner's hello with the empty reply of a dead link.
            isStandingBy = false
            standbyObserver = nil
            if spare != nil {
                raceFromSpare()
            } else if frames != nil, !isFinished {
                lastHeard = Date()
                watch()
            }
        }
    }

    /// A spare has its owner. Its connection may have died with nothing to
    /// say so, and its hello was answered long ago: so it is the race's
    /// first candidate rather than having won it. A ping goes out where its
    /// hello would (`askCandidates`), and if the host does not answer,
    /// another path is asked as beside any candidate.
    private func raceFromSpare() {
        guard !isFinished, let spare, let path else { return }
        frames = nil
        isReady = false
        network = RemotePathMemory.network
        // Its last address may have changed since the spare was dialled.
        let host = PairedRemoteHostStore.host(id: hostID) ?? host
        (untried, isRelayLed) = Self.plan(hostID: hostID, host: host, network: network)
        // Direct was through a while ago: that a spare died says nothing of
        // it now.
        directAttempt = nil
        attempts = [spare.frames]
        attemptReady(spare.frames, path: path)
        let generation = launchGeneration
        queue.asyncAfter(deadline: .now() + Self.spareHeadStart) { [weak self] in
            guard let self, generation == launchGeneration else { return }
            launchNext()
        }
    }

    private func dial() {
        if let theirs = RemoteHostDirectory.mismatchedVersion(ofHostID: hostID) {
            AppLog.info(.transport, "remote host \(hostID) runs iGhostVT \(theirs), not \(RemoteAccess.appVersion)")
            refusedVersion = theirs
            if isStandingBy {
                finish(lost: true)
            }
            return
        }
        network = RemotePathMemory.network
        if let pinnedDirect {
            (untried, isRelayLed) = ([(.direct(pinnedDirect), 0)], false)
        } else {
            (untried, isRelayLed) = Self.plan(hostID: hostID, host: host, network: network)
        }
        guard !untried.isEmpty else {
            AppLog.warning(.transport, "remote host \(hostID) has no known address and no relay")
            finish(lost: true)
            return
        }
        launchNext()
    }

    /// Orders candidate paths and stagger delays: direct first, the relay
    /// after a head start. Where direct has failed or lost to the relay on
    /// this network (`RemotePathMemory`) and Bonjour does not see the host,
    /// both at once, the relay a hair ahead (`isRelayLed`) — direct that
    /// answers again still wins, and clears the mark.
    private static func plan(
        hostID: String,
        host: PairedRemoteHost,
        network: String?,
    ) -> (paths: [(path: Path, delay: TimeInterval)], isRelayLed: Bool) {
        #if DEBUG
            if UserDefaults.standard.bool(forKey: "RemoteLab.relayOnly") {
                return (RelayConfigurationStore.current.map { [(.relay($0), 0)] } ?? [], false)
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
        if bonjour == nil, paths.count == 2, RemotePathMemory.relayLeads(to: host, on: network) {
            return ([(paths[1].path, 0), (paths[0].path, 0)], true)
        }
        return (paths, false)
    }

    private func launchNext(isRedial: Bool = false) {
        guard !isFinished, frames == nil, !untried.isEmpty else { return }
        let (path, _) = untried.removeFirst()
        launchGeneration += 1
        // A link standing by is trusted as soon as TLS is ready
        // (`attemptReady`), so it never False Starts.
        let falseStarts = !isStandingBy && !isRedial && Self.falseStarts
        let frames = RemoteFrameConnection(connection: makeConnection(path, falseStart: falseStarts), queue: queue)
        // The hello offers it (`transmit`); the host compresses nothing
        // before it has checked the proof that comes with the offer.
        frames.acceptsCompressedInput = true
        frames.onReady = { [weak self, weak frames] in
            guard let self, let frames else { return }
            guard !falseStarts || Self.exporterSecret(frames.connection) != nil else {
                redial(frames, path: path)
                return
            }
            if isRedial {
                Self.falseStarts = false
            }
            attemptReady(frames, path: path)
        }
        frames.onFrame = { [weak self, weak frames] header, object in
            guard let self, let frames else { return }
            attemptReceived(frames, header, object)
        }
        frames.onClosed = { [weak self, weak frames] reason in
            guard let self, let frames else { return }
            attemptClosed(frames, path: path, reason: reason)
        }
        attempts.append(frames)
        if case let .direct(endpoint) = path, endpoint == host.lastEndpoint {
            directAttempt = frames
            directDialledAt = .now()
        }
        frames.start()
        guard let next = untried.first else { return }
        let generation = launchGeneration
        queue.asyncAfter(deadline: .now() + next.delay) { [weak self] in
            guard let self, generation == launchGeneration else { return }
            launchNext()
        }
    }

    /// TLS said ready ahead of the host's Finished, and has no secret yet
    /// for the hello's proof: seen on no OS so far, and not ruled out before
    /// iOS 26 and macOS 27. The path is dialled again as 1.7.0 (462) dials
    /// it, without False Start. Through that way, it is how every path is
    /// dialled from now on; a host that refuses this device can have taken
    /// the secret away too, and refuses the redial.
    private func redial(_ attempt: RemoteFrameConnection, path: Path) {
        guard frames == nil, !isFinished else { return }
        AppLog.warning(.transport, "remote link to \(host.name): TLS has no secret under False Start, dialling without it")
        attempts.removeAll { $0 === attempt }
        attempt.onClosed = nil
        attempt.close(reason: "no exporter secret")
        // The relay's head start begins again. Already dialled, it gives
        // direct none.
        if !path.isRelay, untried.isEmpty {
            isRelayLed = true
        }
        untried.insert((path, 0), at: 0)
        launchNext(isRedial: true)
    }

    private func makeConnection(_ path: Path, falseStart: Bool) -> NWConnection {
        let parameters = RemoteTLS.parameters(
            keys: [RemoteTLS.Key(identity: Data(host.deviceID.utf8), secret: host.deviceKey)],
            serverName: hostID,
            falseStart: falseStart,
        )
        switch path {
        case let .direct(endpoint):
            RemoteNetwork.keepOnLocalNetwork(parameters, to: endpoint)
            return NWConnection(to: endpoint, using: parameters)
        case let .relay(configuration):
            return NWConnection(to: configuration.endpoint, using: parameters)
        }
    }

    /// A path is through TLS. A link standing by sends nothing to be
    /// answered, and offers no False Start, so TLS ready is the host's
    /// proof and it is chosen now. Otherwise the host's answer chooses.
    private func attemptReady(_ attempt: RemoteFrameConnection, path: Path) {
        guard frames == nil, !isFinished else { return }
        if candidates.isEmpty {
            isDirectBeaten = path.isRelay && !isRelayLed && attempts.contains { $0 === directAttempt }
        }
        guard !isStandingBy else {
            commit(attempt, path: path)
            return
        }
        if isReceivingPaused {
            attempt.setReceivingPaused(true)
        }
        candidates.append(Candidate(frames: attempt, path: path))
        let limit = Self.candidateAnswerLimit
        queue.asyncAfter(deadline: .now() + limit) { [weak self, weak attempt] in
            guard let self, let attempt, candidates.contains(where: { $0.frames === attempt }) else { return }
            giveUp(attempt, reason: "nothing from the host in \(Int(limit)) s")
        }
        watchNetwork()
        if candidates.count == 1 {
            favorFirstCandidate()
        } else {
            askCandidates()
        }
    }

    private func favorFirstCandidate() {
        othersAskedAt = .now() + Self.firstCandidateLimit
        queue.asyncAfter(deadline: othersAskedAt) { [weak self] in
            self?.askCandidates()
        }
        askCandidates()
    }

    /// Sends each candidate what it is due. Sending a hello can close the
    /// connection (`transmit`), and the next one is then due more.
    private func askCandidates() {
        let asksOthers = !isReceivingPaused && DispatchTime.now() >= othersAskedAt
        for candidate in candidates {
            while candidates.contains(where: { $0 === candidate }) {
                let isFirst = candidate === candidates.first
                let count = isFirst ? queuedBeforeReady.count : min(asksOthers ? 1 : 0, queuedBeforeReady.count)
                guard candidate.sentCount < count else { break }
                let item = queuedBeforeReady[candidate.sentCount]
                candidate.sentCount += 1
                if candidate.frames === spare?.frames, Self.isHello(item.message) {
                    // Said already: the host is asked for a sign of life.
                    ping(over: candidate.frames)
                } else {
                    transmit(item.message, tag: item.tag, over: candidate.frames)
                }
            }
        }
    }

    private func attemptReceived(_ attempt: RemoteFrameConnection, _ header: IOWire.Header, _ object: xpc_object_t) {
        if let candidate = candidates.first(where: { $0.frames === attempt }) {
            commit(attempt, path: candidate.path)
        }
        guard attempt === frames else { return }
        received(header, object)
    }

    /// Closes a connection this end no longer waits for. A close would
    /// still deliver what the owner sent on it once its path recovers, and
    /// an attach that late takes the session from the path that has it by
    /// then. A reset drops that, but not what the network already has
    /// (`leftAttachBehind`).
    private func drop(_ attempt: RemoteFrameConnection, reason: String) {
        if let candidate = candidates.first(where: { $0.frames === attempt }), candidate.sentCount > 0 {
            attempt.connection.forceCancel()
        }
        attempt.close(reason: reason)
    }

    /// Drops an attempt while the race goes on without it. Its silence says
    /// nothing of direct (`RemotePathMemory`): no other path did better yet.
    private func giveUp(_ attempt: RemoteFrameConnection, reason: String) {
        if attempt === directAttempt {
            directAttempt = nil
        }
        drop(attempt, reason: reason)
    }

    /// `winner` is the link's connection from now on.
    private func commit(_ winner: RemoteFrameConnection, path: Path) {
        guard frames == nil, !isFinished else { return }
        frames = winner
        self.path = path
        if isReceivingPaused {
            winner.setReceivingPaused(true)
        }
        if path.isRelay, let first = candidates.first, first.frames === directAttempt {
            // It had the host to itself, and the relay answered first.
            isDirectBeaten = true
        }
        if let spare, spare.frames !== winner {
            self.spare = nil
        }
        let ownersHello = spare == nil ? nil : queuedBeforeReady.first { Self.isHello($0.message) }
        untried.removeAll()
        for attempt in attempts where attempt !== winner {
            attempt.onClosed = nil
            attempt.onFrame = nil
            drop(attempt, reason: "another path answered first")
        }
        attempts.removeAll()
        let sentCount = candidates.first { $0.frames === winner }?.sentCount ?? 0
        if candidates.contains(where: { $0.frames !== winner && $0.sentCount > 1 }) {
            leftAttachBehind = true
        }
        candidates.removeAll()
        AppLog.info(.transport, "remote link to \(host.name) \(path.isRelay ? "through the relay" : "direct")")
        ready(afterSending: sentCount)
        lastHeard = Date()
        // Once what waited for the connection is on its way.
        if !path.isRelay {
            RemotePathMemory.noteDirectAnswered(to: host, on: network)
        } else if isDirectBeaten {
            RemotePathMemory.noteDirectFailed(to: host, on: network)
            askDirectAgain()
        }
        if isStandingBy {
            standbyObserver?(true)
        } else {
            watch()
        }
        if let spare, let ownersHello {
            pendingReplies.removeValue(forKey: ownersHello.tag)?(xpc_copy(spare.helloReply) ?? spare.helloReply)
        }
    }

    private static func isHello(_ message: xpc_object_t) -> Bool {
        xpc_dictionary_get_uint64(message, iGhostVTWireKey.operation) == iGhostVTOperation.hello.rawValue
    }

    /// Direct lost to the relay by the clock alone: it may lead nowhere, or
    /// the host was slow to answer on both. Now that the host answers,
    /// direct has as long again as it just had. An answer by then clears
    /// the mark (`commit`); a path that is only slower than the relay does
    /// not make it.
    private func askDirectAgain() {
        let queue = DispatchQueue(label: "wiki.qaq.ighostvt.remote.direct-again")
        guard let endpoint = host.lastEndpoint, let link = RemoteDaemonLink(hostID: hostID, queue: queue) else { return }
        AppLog.info(.transport, "remote link to \(host.name): the relay answered first; asking direct again")
        link.pinnedDirect = endpoint
        link.activate { _ in }
        // Marked spare: it asks for nothing past the hello, so a host does
        // not count it as a device connected. 1.7.0 (462) ignores the key.
        let hello = XPCWire.message(.hello)
        xpc_dictionary_set_bool(hello, iGhostVTWireKey.spare, true)
        link.send(hello) { _ in link.cancel() }
        let now = DispatchTime.now()
        let limit = Double(now.uptimeNanoseconds - directDialledAt.uptimeNanoseconds) / 1e9
        queue.asyncAfter(deadline: now + limit) { link.cancel() }
    }

    /// Starts what a link does once its owner has it: the heartbeat, and
    /// watching the network change under it.
    private func watch() {
        startHeartbeat()
        watchNetwork()
        // The connection's own word, at once and undebounced: its route
        // went away (Wi-Fi off, the VPN it ran through down), or its path
        // moved. Delivered on `queue`, the connection's; neither handler
        // reports the state a ready connection is already in.
        guard dialsReplacement, let frames else { return }
        connectionPath = frames.connection.currentPath
        frames.connection.viabilityUpdateHandler = { [weak self, weak frames] isViable in
            guard let self, let frames, self.frames === frames else { return }
            viabilityChanged(isViable)
        }
        frames.connection.pathUpdateHandler = { [weak self, weak frames] path in
            guard let self, let frames, self.frames === frames else { return }
            connectionPathChanged(path)
        }
        // What says a better connection may be there: the system's word
        // for this connection (Wi-Fi back under one on cellular), and
        // Bonjour finding the host again. A cheaper network settling is
        // the third (`networkChanged`).
        frames.connection.betterPathUpdateHandler = { [weak self, weak frames] isBetter in
            guard isBetter, let self, let frames, self.frames === frames else { return }
            wantUpgrade("a better path is available")
        }
        directObserver = NotificationCenter.default.addObserver(
            forName: RemoteHostDirectory.hostsResolved,
            object: nil,
            queue: nil,
        ) { [weak self] note in
            guard let link = self,
                  let hostIDs = note.userInfo?[RemoteHostDirectory.hostIDsKey] as? Set<String>,
                  hostIDs.contains(link.hostID)
            else { return }
            link.queue.async { [weak link] in link?.wantUpgrade("the host is on this network") }
        }
    }

    /// From the first candidate on: it may wait on a host the device can no
    /// longer reach.
    private func watchNetwork() {
        guard pathObserver == nil else { return }
        pathObserver = NotificationCenter.default.addObserver(
            forName: NetworkPathWatcher.pathDidChange,
            object: nil,
            queue: nil,
        ) { [weak self] note in
            let isSatisfied = note.userInfo?[NetworkPathWatcher.isSatisfiedKey] as? Bool ?? true
            let isExpensive = note.userInfo?[NetworkPathWatcher.isExpensiveKey] as? Bool ?? true
            guard let link = self else { return }
            link.queue.async { [weak link] in
                link?.networkChanged(isSatisfied: isSatisfied, isExpensive: isExpensive)
            }
        }
    }

    private func attemptClosed(_ attempt: RemoteFrameConnection, path: Path, reason: String) {
        if attempt === frames {
            AppLog.info(.transport, "remote link to \(host.name) closed: \(reason)")
            // Taken down by the network change it was in doubt over: the
            // owner reconnects at once, over a connection dialled now.
            dropUpgrade()
            if doubt != nil || isRouteLost, !replacementFailed {
                dialReplacement()
            }
            finish(lost: true)
            return
        }
        attempts.removeAll { $0 === attempt }
        let position = candidates.firstIndex { $0.frames === attempt }
        let candidate = position.map { candidates.remove(at: $0) }
        if let candidate, candidate.sentCount > 1 {
            leftAttachBehind = true
        }
        if attempt === spare?.frames {
            spare = nil
        }
        AppLog.info(
            .transport,
            "remote link to \(host.name) \(path.isRelay ? "through the relay" : "direct") failed\(candidate == nil ? "" : " before the host answered"): \(reason)",
        )
        // Only an organic direct failure counts; race losers have `onClosed`
        // cleared, one given up is no longer `directAttempt`, and a link
        // dialled to move to is not one. Nor is one through after another:
        // a host closes a connection nothing is sent on, and whether direct
        // lost is for the relay's answer to say (`isDirectBeaten`). Noted
        // once the next path is under way.
        defer {
            if attempt === directAttempt, pinnedDirect == nil, position ?? 0 == 0 {
                RemotePathMemory.noteDirectFailed(to: host, on: network)
            }
        }
        guard frames == nil else { return }
        if position == 0, !candidates.isEmpty {
            favorFirstCandidate()
            return
        }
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
            if Self.isHello(message) {
                // Heard from since it was taken, so as good as just said.
                if let spare, isReady {
                    reply(xpc_copy(spare.helloReply) ?? spare.helloReply)
                    return
                }
                // Every link says hello — a tab's, a menu's, an update's —
                // and its answer says what the host runs.
                let hostID = hostID
                pendingReplies[tag] = { answer in
                    RemoteHostVersions.note(answer, fromHostID: hostID)
                    RemoteSpareLinks.noteHello(answer, fromHostID: hostID)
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
        if isReady, let frames {
            transmit(message, tag: tag, over: frames)
        } else {
            queuedBeforeReady.append((tag, message))
            askCandidates()
        }
    }

    /// `sentCount`: how much of `queuedBeforeReady` this connection has had.
    private func ready(afterSending sentCount: Int) {
        guard let frames else { return }
        isReady = true
        PairedRemoteHostStore.noteReached(frames.connection, forHostID: hostID, viaRelay: isViaRelay)
        let queued = queuedBeforeReady.dropFirst(sentCount)
        queuedBeforeReady.removeAll()
        for item in queued {
            transmit(item.message, tag: item.tag, over: frames)
        }
    }

    private func transmit(_ message: xpc_object_t, tag: UInt64, over frames: RemoteFrameConnection) {
        lastSent = Date()
        if Self.isHello(message) {
            guard let exporter = Self.exporterSecret(frames.connection) else {
                giveUp(frames, reason: "no exporter secret")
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

    private func startHeartbeat() {
        guard !isHeartbeating else { return }
        isHeartbeating = true
        heartbeat()
    }

    /// Pings links quiet in either direction and drops links silent past `linkReplyLimit`.
    private func heartbeat() {
        queue.asyncAfter(deadline: .now() + RemoteAccess.linkPingInterval / 3) { [weak self] in
            guard let self, !isFinished else { return }
            // A spare just taken has none until the host answers.
            guard let frames else {
                heartbeat()
                return
            }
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

    /// The device's network settled on another path (`NetworkPathWatcher`):
    /// with none at all the link is given up at once; otherwise the host is
    /// asked rather than waiting out TCP's timeouts, and on a cheap network
    /// a relayed link tries direct once the host has answered.
    private func networkChanged(isSatisfied: Bool, isExpensive: Bool) {
        guard !isFinished, !candidates.isEmpty || (isReady && frames != nil) else { return }
        guard isSatisfied else {
            AppLog.info(.transport, "remote link to \(host.name): the network went away")
            // Nothing to dial over: the owner backs off until it returns.
            dropReplacement()
            finish(lost: true)
            return
        }
        // None chosen yet. What was dialled before the change has as long to
        // answer as a chosen connection. The first candidate ends the link
        // then, as a chosen one would: only the owner's next link dials its
        // path over the network there is now.
        guard candidates.isEmpty else {
            // The host may be long with the hello's answer; a ping is
            // answered meanwhile, and chooses the path. Not before the hello.
            for candidate in candidates where candidate.sentCount > 0 {
                ping(over: candidate.frames)
            }
            let dialled = attempts
            queue.asyncAfter(deadline: .now() + RemoteAccess.pathChangeReplyLimit) { [weak self] in
                guard let self, frames == nil, !isFinished else { return }
                if let first = candidates.first, dialled.contains(where: { $0 === first.frames }) {
                    AppLog.info(.transport, "remote link to \(host.name): no answer after the network changed")
                    finish(lost: true)
                    return
                }
                for attempt in dialled where attempts.contains(where: { $0 === attempt }) {
                    giveUp(attempt, reason: "nothing from the host since the network changed")
                }
            }
            return
        }
        replacementFailed = false
        enterDoubt("the network changed")
        if !isExpensive {
            wantUpgrade("the network changed")
        }
    }

    private func viabilityChanged(_ viable: Bool) {
        guard viable != isViable else { return }
        isViable = viable
        if viable {
            reconsider()
        } else {
            enterDoubt("its route went away")
        }
    }

    private func connectionPathChanged(_ path: NWPath) {
        let previous = connectionPath
        connectionPath = path
        // The first report is where the connection already was.
        guard let previous, previous != path else { return }
        replacementFailed = false
        enterDoubt(path.status == .unsatisfied ? "its route went away" : "its path changed")
    }

    private var isRouteLost: Bool {
        !isViable || connectionPath?.status == .unsatisfied
    }

    /// Asks the host whether this connection still works; `reconsider`
    /// decides from what follows (`LinkDoubt`). Every host on the release
    /// line answers the ping, direct or relayed.
    private func enterDoubt(_ why: String) {
        guard !isFinished, isReady, let frames else { return }
        // Dialled over the network that just changed: tried again once the
        // host has answered.
        if isReplacementAnUpgrade {
            AppLog.info(.transport, "remote link to \(host.name): \(why); trying direct again after the host answers")
            dropReplacement()
            upgradeReason = upgradeReason ?? why
        }
        // A doubt the host has spoken in since can no longer run out: a new
        // change asks again, as every change always did.
        if let doubt, lastHeard.timeIntervalSinceReferenceDate >= doubt.since {
            self.doubt = nil
        }
        if doubt == nil {
            doubtGeneration &+= 1
            let generation = doubtGeneration
            doubt = LinkDoubt(
                since: Date().timeIntervalSinceReferenceDate,
                replyLimit: RemoteAccess.pathChangeReplyLimit,
            )
            AppLog.info(.transport, "remote link to \(host.name): \(why); asking the host")
            ping(over: frames) { [weak self] in
                self?.doubtAnswered(generation)
            }
        }
        reconsider()
    }

    private func doubtAnswered(_ generation: Int) {
        guard !isFinished, doubt != nil, generation == doubtGeneration else { return }
        doubt = nil
        if replacement != nil {
            AppLog.info(.transport, "remote link to \(host.name): the host answered; keeping this connection")
            dropReplacement()
        }
        considerUpgrade()
    }

    private func reconsider() {
        guard let doubt, !isFinished else { return }
        lookGeneration &+= 1
        let replacementState: LinkDoubt.Replacement = if let replacement {
            isReplacementReady && !replacement.isFinished ? .ready : .dialling
        } else if dialsReplacement, !replacementFailed {
            .none
        } else {
            .unavailable
        }
        let now = Date().timeIntervalSinceReferenceDate
        let isRouteLost = isRouteLost
        let verdict = doubt.verdict(
            now: now,
            heard: lastHeard.timeIntervalSinceReferenceDate,
            routeLost: isRouteLost,
            replacement: replacementState,
        )
        if verdict.isLost {
            let why = isRouteLost && replacementState == .ready
                ? "its route is gone and a new connection is through"
                : "no answer after the network changed"
            let next = switch replacementState {
            case .ready, .dialling: "; moving to the new connection"
            case .none, .unavailable: ""
            }
            AppLog.info(.transport, "remote link to \(host.name): \(why)\(next)")
            finish(lost: true)
            return
        }
        if verdict.dialsReplacement {
            dialReplacement()
        }
        guard let next = verdict.nextLook else { return }
        let generation = lookGeneration
        // A hair late, so the deadline has passed by the clock `verdict` reads.
        queue.asyncAfter(deadline: .now() + max(0, next - now) + 0.01) { [weak self] in
            guard let self, generation == lookGeneration else { return }
            reconsider()
        }
    }

    /// A second connection to the host, raced over the paths as any link's,
    /// that stands by without a frame sent: the host sees a hello on it only
    /// if this link is lost and the owner reconnects over it.
    private func dialReplacement() {
        guard dialsReplacement, replacement == nil, !isFinished,
              let fresh = RemoteDaemonLink(hostID: hostID, queue: queue, dialsReplacement: true)
        else { return }
        AppLog.info(.transport, "remote link to \(host.name): dialling a replacement meanwhile")
        replacement = fresh
        isReplacementReady = false
        fresh.isStandingBy = true
        fresh.standbyObserver = { [weak self, weak fresh] isThrough in
            guard let self, let fresh, replacement === fresh else { return }
            if isThrough {
                isReplacementReady = true
            } else {
                replacement = nil
                replacementFailed = true
            }
            reconsider()
        }
        fresh.dial()
    }

    /// A spare for `RemoteSpareLinks`: dialled as a replacement is, it
    /// then says a hello marked `spare` — so a host does not count it as a
    /// device connected until it is used — and keeps the connection with
    /// the heartbeat's pings until an owner activates it. `onChange` is
    /// told, on `queue`, once the host answered (true), and once if it
    /// fails or is lost before an owner has it (false).
    static func makeSpare(
        hostID: String,
        queue: DispatchQueue,
        onChange: @escaping @Sendable (RemoteDaemonLink, Bool) -> Void,
    ) -> RemoteDaemonLink? {
        guard let spare = RemoteDaemonLink(hostID: hostID, queue: queue, dialsReplacement: true) else { return nil }
        queue.async {
            spare.isStandingBy = true
            spare.standbyObserver = { [weak spare] isThrough in
                if !isThrough, let spare {
                    onChange(spare, false)
                }
            }
            spare.dial()
            let hello = XPCWire.message(.hello)
            xpc_dictionary_set_bool(hello, iGhostVTWireKey.spare, true)
            let tag = spare.nextTag
            spare.nextTag &+= 1
            spare.pendingReplies[tag] = { [weak spare] answer in
                guard let spare, !spare.isFinished else { return }
                RemoteHostVersions.note(answer, fromHostID: hostID)
                RemoteSpareLinks.noteHello(answer, fromHostID: hostID)
                guard XPCWire.replyCode(of: answer) == .success else {
                    spare.finish(lost: true)
                    return
                }
                guard let frames = spare.frames else { return }
                spare.spare = (frames, answer)
                spare.startHeartbeat()
                if spare.isStandingBy {
                    onChange(spare, true)
                }
            }
            spare.enqueue(hello, tag: tag)
        }
        return spare
    }

    private func dropReplacement() {
        guard let replacement else { return }
        self.replacement = nil
        isReplacementReady = false
        isReplacementAnUpgrade = false
        replacement.standbyObserver = nil
        replacement.finish(lost: false)
    }

    func takeReplacement() -> DaemonLink? {
        guard let replacement else { return nil }
        self.replacement = nil
        isReplacementReady = false
        isReplacementAnUpgrade = false
        replacement.standbyObserver = nil
        return replacement
    }

    var isLive: Bool {
        !isFinished
    }

    func offerBetterConnections(_ moveOver: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            guard dialsReplacement, !isFinished else { return }
            betterConnectionOffer = moveOver
            // Dialled a while ago, and told nothing since of a better way
            // to the host: looked for once, where a link dialled now would.
            if spare != nil {
                spare = nil
                wantUpgrade("a spare was dialled before it was needed")
            }
        }
    }

    /// Read on `queue`: whether a spare is worth its owner's time. One not
    /// heard from lately, though the heartbeat asks, is dead for all anyone
    /// knows.
    var isFitSpare: Bool {
        isLive && isHostStillPaired && Date().timeIntervalSince(lastHeard) < Self.spareQuietLimit
    }

    /// With the key this link proves itself with.
    var isHostStillPaired: Bool {
        PairedRemoteHostStore.host(id: hostID)?.deviceKey == host.deviceKey
    }

    /// Called on `queue`: a spare's host answered a request of no owner's,
    /// as it would have on a connection of its own.
    func noteReached() {
        guard let frames else { return }
        PairedRemoteHostStore.noteReached(frames.connection, forHostID: hostID, viaRelay: isViaRelay)
    }

    /// Two of the heartbeat's pings. Settable for tests.
    nonisolated(unsafe) static var spareQuietLimit = RemoteAccess.linkPingInterval * 2

    /// Relayed, or on an expensive or constrained (Low Data Mode) network.
    private var isOnCostlyPath: Bool {
        isViaRelay || isOnExpensiveNetwork
    }

    private var isOnExpensiveNetwork: Bool {
        guard let path = frames?.connection.currentPath else { return false }
        return path.isExpensive || path.isConstrained
    }

    private func wantUpgrade(_ why: String) {
        guard betterConnectionOffer != nil, !isFinished, isReady, frames != nil, isOnCostlyPath else { return }
        upgradeReason = why
        considerUpgrade()
    }

    /// Dials direct for the owner to move to, unless something comes first:
    /// a doubt, or a connection already dialled, is settled before it; and
    /// a try in the last `upgradeInterval` waits that out.
    private func considerUpgrade() {
        guard let why = upgradeReason, !isFinished, isReady, frames != nil,
              doubt == nil, replacement == nil
        else { return }
        guard isOnCostlyPath,
              let endpoint = RemoteHostDirectory.endpoint(forHostID: hostID)
              ?? (PairedRemoteHostStore.host(id: hostID) ?? host).lastEndpoint
        else {
            upgradeReason = nil
            return
        }
        if let lastUpgradeTry {
            let wait = Self.upgradeInterval - Date().timeIntervalSince(lastUpgradeTry)
            if wait > 0 {
                upgradeGeneration &+= 1
                let generation = upgradeGeneration
                queue.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self, generation == upgradeGeneration else { return }
                    considerUpgrade()
                }
                return
            }
        }
        upgradeReason = nil
        dialUpgrade(to: endpoint, because: why)
    }

    /// A direct connection, and nothing else, that stands by as a
    /// replacement does. Through within `upgradeAnswerLimit` on a cheap
    /// network, it is offered to the owner; otherwise it is closed without
    /// a frame sent, and this link carries on as it was.
    private func dialUpgrade(to endpoint: NWEndpoint, because why: String) {
        guard let fresh = RemoteDaemonLink(hostID: hostID, queue: queue, dialsReplacement: true) else { return }
        AppLog.info(
            .transport,
            "remote link to \(host.name) \(isViaRelay ? "through the relay" : "on an expensive network"): \(why); trying direct",
        )
        replacement = fresh
        isReplacementReady = false
        isReplacementAnUpgrade = true
        fresh.pinnedDirect = endpoint
        fresh.isStandingBy = true
        fresh.standbyObserver = { [weak self, weak fresh] isThrough in
            guard let self, let fresh, replacement === fresh else { return }
            upgradeEnded(fresh, isThrough: isThrough)
        }
        fresh.dial()
        queue.asyncAfter(deadline: .now() + Self.upgradeAnswerLimit) { [weak self, weak fresh] in
            guard let self, let fresh, replacement === fresh, !isReplacementReady else { return }
            AppLog.info(
                .transport,
                "remote link to \(host.name): direct not through in \(Int(Self.upgradeAnswerLimit)) s; staying",
            )
            lastUpgradeTry = Date()
            dropReplacement()
        }
    }

    private func upgradeEnded(_ fresh: RemoteDaemonLink, isThrough: Bool) {
        lastUpgradeTry = Date()
        // Direct beats the relay on the same kind of network; it never
        // trades a cheap one for an expensive one.
        let isBetter = !fresh.isOnExpensiveNetwork || (isViaRelay && isOnExpensiveNetwork)
        if isThrough, isBetter {
            isReplacementReady = true
            AppLog.info(.transport, "remote link to \(host.name): direct is through; offering it")
            betterConnectionOffer?()
            // Taken: the owner moves over it, and closes this link.
            guard replacement === fresh else { return }
            AppLog.info(.transport, "remote link to \(host.name): the session cannot move now; staying")
        } else {
            AppLog.info(
                .transport,
                "remote link to \(host.name): \(isThrough ? "direct is on an expensive network too" : "direct did not answer"); staying",
            )
        }
        dropReplacement()
    }

    /// A link lost, or in doubt, recovers over a connection the race picks.
    private func dropUpgrade() {
        if isReplacementAnUpgrade {
            dropReplacement()
        }
    }

    /// `answered` runs only for the host's own reply, never for the empty
    /// one a dead link hands every request.
    private func ping(over frames: RemoteFrameConnection, answered: (@Sendable () -> Void)? = nil) {
        let ping = XPCWire.message(.ping)
        let tag = nextTag
        nextTag &+= 1
        pendingReplies[tag] = { reply in
            guard let answered, XPCWire.validReplyCode(of: reply) == .success else { return }
            answered()
        }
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
        doubt = nil
        dropUpgrade()
        upgradeReason = nil
        betterConnectionOffer = nil
        if let pathObserver {
            NotificationCenter.default.removeObserver(pathObserver)
            self.pathObserver = nil
        }
        if let directObserver {
            NotificationCenter.default.removeObserver(directObserver)
            self.directObserver = nil
        }
        untried.removeAll()
        for attempt in attempts where attempt !== frames {
            attempt.onClosed = nil
            drop(attempt, reason: "link finished")
        }
        attempts.removeAll()
        candidates.removeAll()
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
            // The owner takes the replacement here, if it reconnects over one.
            handler?(.lost)
        }
        dropReplacement()
        if let standbyObserver {
            self.standbyObserver = nil
            standbyObserver(false)
        }
    }
}
