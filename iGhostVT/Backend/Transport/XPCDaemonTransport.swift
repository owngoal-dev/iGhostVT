import Darwin
import Dispatch
import Foundation
@preconcurrency import XPC

/// Terminal I/O transport backed by `ighostvtd` (local XPC or remote TLS via `DaemonEndpoint`).
final class XPCDaemonTransport: TerminalTransport, @unchecked Sendable {
    /// A spare's (`RemoteSpareLinks`), when this transport took one: a
    /// link delivers on its queue, which must be this one.
    private let queue: DispatchQueue
    private let lock = NSLock()
    let endpoint: DaemonEndpoint
    private var connection: DaemonLink?
    private var sessionID: UInt64?
    /// Confined to `queue`.
    private var latestViewport: (columns: Int, rows: Int)?
    /// Last grid confirmed by or sent to the daemon; cleared on disconnect to deduplicate `TIOCSWINSZ`.
    private var appliedViewport: (columns: Int, rows: Int)?
    private var _onEvent: (@Sendable (TerminalTransportEvent) -> Void)?
    private var _onSessionExit: (@Sendable (UInt64, Int32) -> Void)?

    private var resumeSessionID: UInt64?
    private let reopensLostSession: Bool
    /// Confined to `queue`.
    private var takesOver = false

    /// Disconnect/close requested mid-open/attach is applied when the reply arrives so the shell is not orphaned. Confined to `queue`.
    private enum DeferredEnd { case detach, close }
    private var deferredEnd: DeferredEnd?
    /// Self-retained until `dropConnection()` while a deferred end awaits the reply, since the owner drops us immediately.
    private var retainedForDeferredEnd: XPCDaemonTransport?

    private let shellPath: String?
    private let inheritDirectoryFrom: UInt64?
    private let outputPosition: SessionOutputPosition?
    private let startDirectory: String?

    var onEvent: (@Sendable (TerminalTransportEvent) -> Void)? {
        get { lock.withLock { _onEvent } }
        set { lock.withLock { _onEvent = newValue } }
    }

    /// Delivered on `queue` immediately before `.disconnected` when the shell process exits on its own.
    var onSessionExit: (@Sendable (UInt64, Int32) -> Void)? {
        get { lock.withLock { _onSessionExit } }
        set { lock.withLock { _onSessionExit = newValue } }
    }

    var endpointDescription: String {
        let hostName = endpoint.remoteHostName
        return lock.withLock {
            guard let sessionID else {
                return hostName ?? String(localized: "Terminal")
            }
            if let hostName {
                return String.localizedStringWithFormat(
                    NSLocalizedString(
                        "Session %lld on %@",
                        comment: "Tab title for a remote shell that has not set one; %@ is the other device",
                    ),
                    Int(clamping: sessionID),
                    hostName,
                )
            }
            return String.localizedStringWithFormat(
                NSLocalizedString("Session %lld", comment: "Tab title for a shell that has not set one"),
                Int(clamping: sessionID),
            )
        }
    }

    var currentSessionID: UInt64? {
        lock.withLock { sessionID }
    }

    init(
        endpoint: DaemonEndpoint = .local,
        shellPath: String? = nil,
        resumeSessionID: UInt64? = nil,
        reopensLostSession: Bool = true,
        inheritDirectoryFrom: UInt64? = nil,
        startDirectory: String? = nil,
        outputPosition: SessionOutputPosition? = nil,
    ) {
        self.endpoint = endpoint
        self.reopensLostSession = reopensLostSession
        self.outputPosition = outputPosition
        if let hostID = endpoint.remoteHostID {
            RemoteSpareLinks.use(hostID: hostID)
        }
        let spare = endpoint.remoteHostID.flatMap { RemoteSpareLinks.take(hostID: $0) }
        self.spare = spare?.link
        queue = spare?.queue ?? DispatchQueue(
            label: "wiki.qaq.ighostvt.client.xpc",
            qos: .userInitiated,
            autoreleaseFrequency: .workItem,
        )
        // Local shell paths do not apply on a remote host.
        let trimmed = endpoint.isRemote ? nil : shellPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.shellPath = (trimmed?.isEmpty ?? true) ? nil : trimmed
        self.resumeSessionID = resumeSessionID
        self.inheritDirectoryFrom = inheritDirectoryFrom
        self.startDirectory = startDirectory
    }

    deinit {
        let (connection, standby, spare) = lock.withLock { (self.connection, self.standby, self.spare) }
        connection?.cancel()
        standby?.cancel()
        spare?.cancel()
        if let hostID = endpoint.remoteHostID {
            RemoteSpareLinks.release(hostID: hostID)
        }
        move?.from.cancel()
        move?.to.cancel()
    }

    // Queued operations capture `self` strongly so a caller dropping its reference right after
    // `disconnect()`/`closeSession()` still delivers the message and cancels the XPC link.

    func connect(takingOver: Bool) {
        emit(.state(.connecting))
        queue.async {
            self.takesOver = takingOver
            self.establish()
        }
    }

    /// Sends input in `inputChunkByteCount` chunks; pastes above `pasteByteCount` tag chunks so backlog refusals emit `.inputRefused` once.
    func send(_ data: Data) {
        guard !data.isEmpty else { return }
        queue.async { self.afterMove { self.write(data) } }
    }

    private func write(_ data: Data) {
        guard let link = attachedLink() else { return }
        let paste = data.count > Self.pasteByteCount ? UInt64.random(in: 1 ... .max) : 0
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = data.index(
                offset,
                offsetBy: iGhostVTProtocol.inputChunkByteCount,
                limitedBy: data.endIndex,
            ) ?? data.endIndex
            let message = XPCWire.message(.write, sessionID: link.sessionID)
            XPCWire.setData(data[offset ..< end], iGhostVTWireKey.data, in: message)
            if paste == 0 {
                link.connection.send(message)
            } else {
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.paste, paste)
                link.connection.send(message) { [weak self] reply in
                    guard let self, XPCWire.replyCode(of: reply) == .inputBacklog,
                          reportedRefusedPaste != paste else { return }
                    reportedRefusedPaste = paste
                    AppLog.warning(.transport, "session \(link.sessionID) refused the rest of a \(data.count) byte paste: its program is not reading")
                    emit(.inputRefused)
                }
            }
            offset = end
        }
    }

    private static let pasteByteCount = 1024
    /// Confined to `queue`.
    private var reportedRefusedPaste: UInt64 = 0

    func updateViewport(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        queue.async {
            self.latestViewport = (columns, rows)
            self.afterMove {
                guard let link = self.attachedLink() else { return }
                self.sendResize(columns: columns, rows: rows, over: link)
            }
        }
    }

    private func sendResize(
        columns: Int,
        rows: Int,
        over link: (connection: DaemonLink, sessionID: UInt64),
    ) {
        if let applied = appliedViewport, applied.columns == columns, applied.rows == rows {
            return
        }
        appliedViewport = (columns, rows)
        let message = XPCWire.message(.resize, sessionID: link.sessionID)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.columns, UInt64(columns))
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.rows, UInt64(rows))
        link.connection.send(message)
    }

    func setSessionAttributes(_ attributes: [String: String]) {
        queue.async { self.afterMove { self.storeSessionAttributes(attributes) } }
    }

    private func storeSessionAttributes(_ attributes: [String: String]) {
        guard let link = attachedLink() else {
            AppLog.warning(.transport, "session attributes not sent: no attached session")
            return
        }
        let message = XPCWire.message(.setSessionAttributes, sessionID: link.sessionID)
        let dictionary = xpc_dictionary_create(nil, nil, 0)
        for (key, value) in attributes {
            xpc_dictionary_set_string(dictionary, key, value)
        }
        xpc_dictionary_set_value(message, iGhostVTWireKey.attributes, dictionary)
        link.connection.send(message) { reply in
            switch XPCWire.replyCode(of: reply) {
            case .success:
                break
            case let code:
                AppLog.error(
                    .transport,
                    "session \(link.sessionID) attributes not stored: reply code \(code.rawValue)",
                )
            }
        }
    }

    /// Detaches without killing the daemon-side shell.
    func disconnect() {
        queue.async {
            self.stayToEnd()
            self.afterMove { self.detach() }
            self.endDuringMove()
        }
    }

    private func detach() {
        if deferEnd(.detach) {
            return
        }
        if let link = attachedLink() {
            link.connection.send(XPCWire.message(.detachSession, sessionID: link.sessionID))
        }
        teardown(reason: nil)
    }

    /// Terminates the daemon-side shell, falling back to a one-shot link if detached or mid-reconnect.
    func closeSession() {
        queue.async {
            self.stayToEnd()
            self.afterMove { self.close() }
            self.endDuringMove()
        }
    }

    private func close() {
        if deferEnd(.close) {
            return
        }
        let sessionID = lock.withLock { () -> UInt64? in
            defer { self.resumeSessionID = nil }
            return self.resumeSessionID
        }
        if let link = attachedLink() {
            link.connection.send(XPCWire.message(.closeSession, sessionID: link.sessionID))
        } else if let sessionID {
            Self.killSession(sessionID, at: endpoint)
        }
    }

    private func deferEnd(_ end: DeferredEnd) -> Bool {
        let isNegotiating = lock.withLock { connection != nil && sessionID == nil }
        guard isNegotiating else { return false }
        if deferredEnd != .close {
            deferredEnd = end
        }
        retainedForDeferredEnd = self
        return true
    }

    private func settleDeferredEnd(sessionID: UInt64?) -> Bool {
        guard let end = deferredEnd else { return false }
        if let sessionID, let connection = lock.withLock({ self.connection }) {
            let operation: iGhostVTOperation = end == .close ? .closeSession : .detachSession
            connection.send(XPCWire.message(operation, sessionID: sessionID))
        }
        if end == .close {
            lock.withLock { resumeSessionID = nil }
        }
        teardown(reason: nil)
        return true
    }

    private func closeDeferredWithoutLink() {
        guard deferredEnd == .close, let id = lock.withLock({ resumeSessionID }) else { return }
        lock.withLock { resumeSessionID = nil }
        Self.killSession(id, at: endpoint)
    }

    struct SessionSummary: Equatable, Sendable {
        let id: UInt64
        let isAttached: Bool
        var holder: String?
        var processName: String?
        var directory: TerminalDirectory?
        var title: String?
    }

    static func listSessions(
        timeout: TimeInterval = 6,
        completion: @escaping @Sendable ([SessionSummary]?) -> Void,
    ) {
        listSessions(at: .local, timeout: timeout, completion: completion)
    }

    static func listShells(
        timeout: TimeInterval = 6,
        completion: @escaping @Sendable ([String]?) -> Void,
    ) {
        DaemonEndpoint.local.request(
            .listShells,
            queueLabel: "wiki.qaq.ighostvt.client.list",
            timeout: timeout,
            decode: shells(in:),
            completion: completion,
        )
    }

    enum HelperReload {
        case underWay
        case notNeeded
        case busy
    }

    /// Nil when the helpers cannot reload.
    static func reloadHelpers(timeout: TimeInterval = 20) async -> HelperReload? {
        await DaemonEndpoint.local.request(
            .reloadHelpers,
            queueLabel: "wiki.qaq.ighostvt.client.reload",
            timeout: timeout,
            decode: { reply in
                switch XPCWire.replyCode(of: reply) {
                case .success:
                    xpc_dictionary_get_bool(reply, iGhostVTWireKey.reloading) ? HelperReload.underWay : .notNeeded
                case .sessionBusy:
                    .busy
                default:
                    nil
                }
            },
        )
    }

    static func listSessions(
        at endpoint: DaemonEndpoint,
        timeout: TimeInterval = 6,
        completion: @escaping @Sendable ([SessionSummary]?) -> Void,
    ) {
        endpoint.request(
            .listSessions,
            queueLabel: "wiki.qaq.ighostvt.client.list",
            timeout: timeout,
            decode: sessions(in:),
            completion: completion,
        )
    }

    private static func sessions(in reply: xpc_object_t) -> [SessionSummary]? {
        guard XPCWire.replyCode(of: reply) == .success,
              let array = xpc_dictionary_get_value(reply, iGhostVTWireKey.sessions),
              xpc_get_type(array) == iGhostVTXPC.typeArray
        else { return nil }
        var rows: [SessionSummary] = []
        for index in 0 ..< xpc_array_get_count(array) {
            let entry = xpc_array_get_value(array, index)
            guard xpc_get_type(entry) == iGhostVTXPC.typeDictionary else { continue }
            rows.append(SessionSummary(
                id: xpc_dictionary_get_uint64(entry, iGhostVTWireKey.sessionID),
                isAttached: xpc_dictionary_get_bool(entry, iGhostVTWireKey.isAttached),
                holder: XPCWire.string(iGhostVTWireKey.holder, in: entry),
                processName: XPCWire.string(iGhostVTWireKey.processName, in: entry),
                directory: XPCWire.string(iGhostVTWireKey.currentDirectory, in: entry).map {
                    TerminalDirectory(path: $0, display: XPCWire.string(iGhostVTWireKey.displayDirectory, in: entry))
                },
                title: xpc_dictionary_get_value(entry, iGhostVTWireKey.attributes)
                    .flatMap { XPCWire.string(iGhostVTSessionAttribute.title, in: $0) }
                    .flatMap { $0.isEmpty ? nil : $0 },
            ))
        }
        return rows
    }

    private static func shells(in reply: xpc_object_t) -> [String]? {
        guard XPCWire.replyCode(of: reply) == .success,
              let array = xpc_dictionary_get_value(reply, iGhostVTWireKey.shells),
              xpc_get_type(array) == iGhostVTXPC.typeArray,
              xpc_array_get_count(array) <= iGhostVTProtocol.maximumListedShellCount
        else { return nil }
        var paths: [String] = []
        for index in 0 ..< xpc_array_get_count(array) {
            let value = xpc_array_get_value(array, index)
            guard xpc_get_type(value) == iGhostVTXPC.typeString,
                  xpc_string_get_length(value) < MAXPATHLEN,
                  let pointer = xpc_string_get_string_ptr(value)
            else { return nil }
            let path = String(cString: pointer)
            guard path.hasPrefix("/") else { return nil }
            paths.append(path)
        }
        return paths
    }

    static func killSession(_ id: UInt64, at endpoint: DaemonEndpoint = .local) {
        endpoint.request(
            .closeSession,
            queueLabel: "wiki.qaq.ighostvt.client.kill",
            // A slow relay takes longer than the default to its hello, and
            // a close that never leaves keeps the shell running.
            timeout: 30,
            configure: { xpc_dictionary_set_uint64($0, iGhostVTWireKey.sessionID, id) },
            decode: { _ in () },
            completion: { _ in },
        )
    }

    /// Synchronously kills local sessions (skipping remote-held ones) and waits for them to exit before `applicationWillTerminate` returns.
    static func closeSessionsForQuit(
        _ ids: [UInt64]?,
        timeout: TimeInterval = 3,
    ) {
        let deadline = DispatchTime.now() + timeout
        let queue = DispatchQueue(label: "wiki.qaq.ighostvt.client.quit", qos: .userInitiated)
        guard let link = XPCDaemonLink(queue: queue) else { return }
        link.activate { _ in }
        let done = DispatchGroup()
        done.enter()
        @Sendable func finish() {
            link.cancel()
            done.leave()
        }
        @Sendable func list(_ completion: @escaping @Sendable ([SessionSummary]?) -> Void) {
            link.send(XPCWire.message(.listSessions)) { reply in
                completion(Self.sessions(in: reply))
            }
        }
        @Sendable func awaitGone(_ targets: Set<UInt64>, then: @escaping @Sendable ([SessionSummary]) -> Void) {
            list { rows in
                guard let rows else { return finish() }
                if !rows.contains(where: { targets.contains($0.id) }) || DispatchTime.now() >= deadline {
                    return then(rows)
                }
                queue.asyncAfter(deadline: .now() + .milliseconds(100)) {
                    awaitGone(targets, then: then)
                }
            }
        }
        link.send(XPCWire.message(.hello)) { reply in
            guard XPCWire.replyCode(of: reply) == .success else { return finish() }
            list { rows in
                guard let rows else { return finish() }
                let held = Set(rows.filter { $0.holder == nil }.map(\.id))
                let targets = ids.map { held.intersection($0) } ?? held
                let kills = DispatchGroup()
                for id in targets {
                    kills.enter()
                    link.send(XPCWire.message(.closeSession, sessionID: id)) { _ in
                        kills.leave()
                    }
                }
                kills.notify(queue: queue) {
                    awaitGone(targets) { _ in
                        finish()
                    }
                }
            }
        }
        _ = done.wait(timeout: deadline)
    }

    // MARK: - Connection lifecycle

    /// Under `lock`; applied to links created later.
    private var isReceivingPaused = false
    /// The connection the lost link dialled before it gave up
    /// (`DaemonLink.takeReplacement()`); the next `connect` reattaches over
    /// it. Under `lock`.
    private var standby: DaemonLink?
    /// The spare taken at init, through TLS and the hello; the first
    /// `connect` goes over it if it is still fit. Under `lock`.
    private var spare: RemoteDaemonLink?

    var canReconnectInPlace: Bool {
        lock.withLock { connection == nil && standby != nil }
    }

    func setReceivingPaused(_ paused: Bool) {
        let connection: DaemonLink? = lock.withLock {
            isReceivingPaused = paused
            return self.connection
        }
        connection?.setReceivingPaused(paused)
        queue.async { [weak self] in
            self?.applyReceivingPausedToMove()
        }
    }

    private func establish() {
        let (standby, spare) = lock.withLock { () -> (DaemonLink?, RemoteDaemonLink?) in
            defer {
                self.standby = nil
                self.spare = nil
            }
            return (self.standby, self.spare)
        }
        // Only the first connect has a spare, and it has no standby.
        let dialled: DaemonLink? = spare?.isFitSpare == true ? spare : standby
        if let spare, dialled !== spare {
            spare.cancel()
        }
        guard let connection = dialled ?? endpoint.makeLink(queue: queue, dialsReplacement: endpoint.isRemote) else {
            emit(.state(.disconnected(
                reason: endpoint.isRemote
                    ? String(localized: "This device is no longer paired. Pair it again in Settings.")
                    : String(localized: "The terminal helper is not running. Restart iGhostVT and try again."),
            )))
            return
        }

        lock.withLock { self.connection = connection }
        connection.activate { [weak self, weak connection] event in
            self?.handle(event, from: connection)
        }
        if lock.withLock({ isReceivingPaused }) {
            connection.setReceivingPaused(true)
        }

        let hello = XPCWire.message(.hello)
        isAwaitingHello = true
        repliesHeldForHello = []
        connection.send(hello) { [weak self] reply in
            guard let self else { return }
            isAwaitingHello = false
            let held = repliesHeldForHello
            repliesHeldForHello = nil
            guard XPCWire.replyCode(of: reply) == .success else {
                closeDeferredWithoutLink()
                teardown(reason: connectFailureReason(reply))
                return
            }
            if let held {
                for deliver in held {
                    deliver()
                }
            } else {
                openOrAttachSession()
            }
        }
        // Pipeline remote attach behind hello to save a round trip; never pipeline open (which could orphan a shell on hello failure).
        if endpoint.isRemote, lock.withLock({ self.resumeSessionID }) != nil {
            openOrAttachSession()
        } else {
            repliesHeldForHello = nil
        }
        queue.asyncAfter(deadline: .now() + Self.helloTimeout) { [weak self] in
            guard let self, isAwaitingHello,
                  lock.withLock({ self.connection === connection }) else { return }
            isAwaitingHello = false
            AppLog.error(.transport, "no hello reply after \(Int(Self.helloTimeout)) s")
            closeDeferredWithoutLink()
            teardown(reason: connectFailureReason(nil))
        }
    }

    private func connectFailureReason(_ reply: xpc_object_t?) -> String {
        guard endpoint.isRemote else {
            return String(localized: "Unable to connect to the terminal helper. Restart iGhostVT and try again.")
        }
        if let reply, XPCWire.replyCode(of: reply) == .unsupportedVersion {
            let theirs = XPCWire.string(iGhostVTWireKey.appVersion, in: reply) ?? ""
            return RemoteVersionText.mismatch(theirs: theirs, name: endpoint.remoteHostName)
        }
        if let reply, let message = XPCWire.string(iGhostVTWireKey.errorMessage, in: reply) {
            return message
        }
        return String(localized: "Unable to reach the other device. Check that remote access is on there, and that both devices are on the same network or use the same relay.")
    }

    /// Generous to tolerate post-reboot system load.
    private static let helloTimeout: TimeInterval = 20
    /// Confined to `queue`.
    private var isAwaitingHello = false
    /// Deferred replies for requests pipelined behind a remote hello. Confined to `queue`.
    private var repliesHeldForHello: [() -> Void]?

    private func sendBehindHello(
        _ message: xpc_object_t,
        over connection: DaemonLink,
        reply handle: @escaping @Sendable (xpc_object_t) -> Void,
    ) {
        guard repliesHeldForHello != nil else {
            connection.send(message, reply: handle)
            return
        }
        connection.send(message) { [weak self] reply in
            guard let self else { return }
            let deliver = { [weak self] in
                guard let self, lock.withLock({ self.connection === connection }) else { return }
                handle(reply)
            }
            if repliesHeldForHello != nil {
                repliesHeldForHello?.append(deliver)
            } else {
                deliver()
            }
        }
    }

    private var hasLoggedFirstOutput = false

    /// Retries local `sessionBusy` for 2s to let a cross-window tab move finish detaching.
    private static let busyAttachRetryLimit = 20
    private static let busyAttachRetryInterval: DispatchTimeInterval = .milliseconds(100)

    private func openOrAttachSession(busyRetries: Int = 0) {
        guard let connection = lock.withLock({ self.connection }) else { return }
        if let resumeSessionID = lock.withLock({ self.resumeSessionID }) {
            noteAsking(for: resumeSessionID)
            noteAttachSent()
            let message = XPCWire.message(.attachSession, sessionID: resumeSessionID)
            if let held = outputPosition?.offset(in: resumeSessionID) {
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.outputOffset, held)
            }
            if takesOver {
                xpc_dictionary_set_bool(message, iGhostVTWireKey.takeover, true)
            }
            sendBehindHello(message, over: connection) { [weak self] reply in
                guard let self else { return }
                noteAttachAnswered(by: reply)
                let code = XPCWire.replyCode(of: reply)
                switch code {
                case .success:
                    if settleDeferredEnd(sessionID: resumeSessionID) {
                        return
                    }
                    lock.withLock { self.sessionID = resumeSessionID }
                    applyAttached(reply, sessionID: resumeSessionID)
                case .sessionBusy:
                    let holder = XPCWire.string(iGhostVTWireKey.holder, in: reply)
                    if holder == nil, !endpoint.isRemote, busyRetries < Self.busyAttachRetryLimit {
                        queue.asyncAfter(deadline: .now() + Self.busyAttachRetryInterval) { [weak self] in
                            guard let self, lock.withLock({ self.connection === connection }) else { return }
                            openOrAttachSession(busyRetries: busyRetries + 1)
                        }
                        return
                    }
                    if settleDeferredEnd(sessionID: nil) {
                        return
                    }
                    expectStrayAttach(leftBy: connection)
                    if !takesBackFromStrayAttach(isRefused: true) {
                        noteHeldElsewhere(holder: holder)
                    }
                default:
                    // The link was lost with the session being taken back:
                    // its `.lost` follows, as for any attached tab.
                    if lock.withLock({ self.sessionID }) != nil, xpc_dictionary_get_value(reply, iGhostVTWireKey.code) == nil {
                        return
                    }
                    if endpoint.isRemote || (!reopensLostSession && code == .unknownSession) {
                        // A codeless reply means the link dropped with attach in flight; send deferred close on a fresh link.
                        if xpc_dictionary_get_value(reply, iGhostVTWireKey.code) == nil {
                            closeDeferredWithoutLink()
                        }
                        if settleDeferredEnd(sessionID: nil) {
                            return
                        }
                        if code == .unknownSession {
                            lock.withLock { self.resumeSessionID = nil }
                            onSessionExit?(resumeSessionID, 0)
                        }
                        teardown(reason: Self.failureReason(reply, code: code))
                    } else {
                        // Local session gone: open a fresh shell in this tab instead of emitting exit (which closes it).
                        lock.withLock { self.resumeSessionID = nil }
                        if settleDeferredEnd(sessionID: nil) {
                            return
                        }
                        openSession()
                    }
                }
            }
            return
        }
        openSession()
    }

    /// The tab that last asked for a session, by host and session. The host
    /// gives a device what another connection of its own holds, so a tab that
    /// ends must not ask again for one that another tab has opened since.
    private static let askedLock = NSLock()
    private nonisolated(unsafe) static var lastAsked: [String: ObjectIdentifier] = [:]

    private func noteAsking(for sessionID: UInt64) {
        Self.askedLock.withLock { Self.lastAsked["\(endpoint) \(sessionID)"] = ObjectIdentifier(self) }
    }

    private func isAskedForByAnother(_ sessionID: UInt64) -> Bool {
        let last = Self.askedLock.withLock { Self.lastAsked["\(endpoint) \(sessionID)"] }
        return last.map { $0 != ObjectIdentifier(self) } ?? false
    }

    /// What a reattach shows: the session as the host has it, and what this
    /// tab missed — or all of it again when the host cannot tell.
    private func applyAttached(_ reply: xpc_object_t, sessionID resumeSessionID: UInt64) {
        let columns = Int(xpc_dictionary_get_uint64(reply, iGhostVTWireKey.columns))
        let rows = Int(xpc_dictionary_get_uint64(reply, iGhostVTWireKey.rows))
        appliedViewport = columns > 0 && rows > 0 ? (columns, rows) : nil
        emit(.state(.connected))
        emit(.sessionResumed(true))
        emitSessionState(in: reply)
        emitSessionAttributes(in: reply, isResumed: true)
        let hostOffset = Self.uint64(iGhostVTWireKey.outputOffset, in: reply)
        let isContinuation = xpc_dictionary_get_bool(reply, iGhostVTWireKey.outputResumed)
        if !isContinuation, xpc_dictionary_get_bool(reply, iGhostVTWireKey.transferUnderway) {
            emit(.transferUnderway)
        }
        let replayData = XPCWire.data(iGhostVTWireKey.data, in: reply)
        AppLog.info(
            .transport,
            isContinuation
                ? "attached session \(resumeSessionID): continuation, \(replayData?.count ?? 0) byte(s) missed"
                : hostOffset != nil
                ? "attached session \(resumeSessionID): replay rebuilt, \(replayData?.count ?? 0) byte(s)"
                : "attached session \(resumeSessionID): raw replay from a host before offsets",
        )
        if let replay = replayData, !replay.isEmpty {
            if isContinuation {
                emit(.received(replay, replay: false))
            } else if hostOffset != nil {
                emit(.received(replay, replay: true))
            } else {
                // Clear screen before raw replay from pre-offset hosts so reconnects don't duplicate history.
                var payload = Data("\u{1B}[H\u{1B}[2J".utf8)
                payload.append(replay)
                emit(.received(payload, replay: true))
            }
        }
        outputPosition?.set(sessionID: resumeSessionID, offset: hostOffset)
        emit(.attachSettled)
        guard let connection = lock.withLock({ self.connection }) else { return }
        expectStrayAttach(leftBy: connection)
        if hostOffset != nil {
            offerMoves(on: connection)
        }
    }

    /// Until when an attach of this tab's may still reach the host over a
    /// connection its link let go (`DaemonLink.leftAttachBehind`); past once
    /// one has. Confined to `queue`, as is the next.
    private var strayAttachUntil: DispatchTime?
    private var hasTakenBack = false
    /// Longer than a network holds on to what it was sent.
    private static let strayAttachLimit: TimeInterval = 60

    private func expectStrayAttach(leftBy connection: DaemonLink) {
        guard connection.leftAttachBehind, strayAttachUntil == nil else { return }
        strayAttachUntil = .now() + Self.strayAttachLimit
    }

    /// An attach the host never answered may still reach it, whether this
    /// transport sent it or one a reconnect replaced.
    private func noteAttachSent() {
        guard endpoint.isRemote, let earlier = outputPosition?.noteAttachSent(),
              .now() < earlier + Self.strayAttachLimit
        else { return }
        strayAttachUntil = .now() + Self.strayAttachLimit
        hasTakenBack = false
    }

    /// A lost link's empty reply is no answer.
    private func noteAttachAnswered(by reply: xpc_object_t) {
        if XPCWire.validReplyCode(of: reply) != nil {
            outputPosition?.noteAttachAnswered()
        }
    }

    /// The session was taken or refused, and an attach of this tab's own may
    /// be what has it: asked for again, without taking over, once after each.
    /// The host lets a device have what another connection of its own holds,
    /// and answers `sessionBusy` if another device has it. It says the
    /// session is taken before it has noted by which connection, and may
    /// refuse this tab until then; a refusal comes after that attach is done
    /// with, so the next is not refused for it.
    private func takesBackFromStrayAttach(isRefused: Bool) -> Bool {
        guard let strayAttachUntil, .now() < strayAttachUntil, isRefused || !hasTakenBack else { return false }
        // Another window that opened it since is what has it.
        if let sessionID = lock.withLock({ sessionID ?? resumeSessionID }), isAskedForByAnother(sessionID) {
            return false
        }
        hasTakenBack = true
        if isRefused {
            self.strayAttachUntil = .now()
        }
        AppLog.info(.transport, "the session is taken, perhaps by this tab's own late attach; attaching again")
        takesOver = false
        openOrAttachSession()
        // What waited for a move goes behind the attach.
        if move != nil, let sessionID = lock.withLock({ sessionID }) {
            stay(sessionID: sessionID, "the session was taken")
        }
        return true
    }

    private func openSession() {
        guard let connection = lock.withLock({ self.connection }) else { return }
        let columns = UInt64(latestViewport?.columns ?? Int(iGhostVTProtocol.defaultColumns))
        let rows = UInt64(latestViewport?.rows ?? Int(iGhostVTProtocol.defaultRows))
        let message = XPCWire.message(.openSession)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.columns, columns)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.rows, rows)
        if let shellPath {
            xpc_dictionary_set_string(message, iGhostVTWireKey.shell, shellPath)
        }
        if let inheritDirectoryFrom {
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.inheritDirectoryFrom, inheritDirectoryFrom)
        }
        if let startDirectory {
            xpc_dictionary_set_string(message, iGhostVTWireKey.startDirectory, startDirectory)
        }
        connection.send(message) { [weak self] reply in
            guard let self else { return }
            let code = XPCWire.replyCode(of: reply)
            guard code == .success else {
                teardown(reason: Self.failureReason(reply, code: code))
                return
            }
            let sessionID = xpc_dictionary_get_uint64(reply, iGhostVTWireKey.sessionID)
            if settleDeferredEnd(sessionID: sessionID) {
                return
            }
            lock.withLock {
                self.sessionID = sessionID
                self.resumeSessionID = sessionID
            }
            appliedViewport = (Int(columns), Int(rows))
            let hostOffset = Self.uint64(iGhostVTWireKey.outputOffset, in: reply)
            outputPosition?.set(sessionID: sessionID, offset: hostOffset)
            if hostOffset != nil {
                offerMoves(on: connection)
            }
            emit(.state(.connected))
            emit(.sessionResumed(false))
            emitSessionState(in: reply)
            emitSessionAttributes(in: reply, isResumed: false)
        }
    }

    private func handle(_ linkEvent: DaemonLinkEvent, from link: DaemonLink?) {
        // Only the current link is listened to, except while a session's
        // attach is out on the connection it moves to: the one it moves from
        // still has it until the takeover, and its output is shown — the
        // attach's answer resends only what is still missing, and should the
        // attach fail, the session goes back from there. That the shell
        // exited is kept for the attach's answer.
        if let move, move.isAttaching, link === move.from || link === move.to, case let .message(event) = linkEvent {
            let sessionID = lock.withLock { self.sessionID }
            if let exitCode = Self.exitCode(in: event, sessionID: sessionID) {
                self.move?.exitCode = exitCode
            } else if link === move.from, !move.isReturning, let sessionID,
                      let data = Self.output(in: event, sessionID: sessionID)
            {
                show(data, sessionID: sessionID)
            }
        }
        guard let link, link === lock.withLock({ self.connection }) else { return }
        guard case let .message(event) = linkEvent else {
            if move?.isAttaching == true, let sessionID = lock.withLock({ sessionID }) {
                moveFailed(sessionID: sessionID, "the connection closed")
                return
            }
            let wasEnding = deferredEnd != nil
            var replacement = link.takeReplacement()
            if let move, !move.isAttaching {
                // Lost just as the session was to move: the connection it
                // was moving to is through, and the reconnect goes over it.
                self.move = nil
                moveGeneration &+= 1
                if move.to.isLive {
                    replacement?.cancel()
                    replacement = move.to
                } else {
                    move.to.cancel()
                }
            }
            guard dropConnection() else {
                replacement?.cancel()
                return
            }
            if wasEnding {
                replacement?.cancel()
                emit(.state(.disconnected(reason: nil)))
                return
            }
            // Set before the event: the owner reconnects at once over it.
            lock.withLock { standby = replacement }
            emit(.state(.interrupted(
                reason: String(localized: "The terminal connection was interrupted. Try again."),
            )))
            return
        }
        // Before the attach's reply, as on any reattach: that reply carries
        // whatever this tab has not seen.
        if move?.isAttaching == true {
            return
        }
        guard xpc_get_type(event) == iGhostVTXPC.typeDictionary,
              xpc_dictionary_get_uint64(event, iGhostVTWireKey.version) == iGhostVTProtocol.version,
              let pushed = iGhostVTEvent(
                  rawValue: xpc_dictionary_get_uint64(event, iGhostVTWireKey.event),
              )
        else { return }

        let eventSessionID = xpc_dictionary_get_uint64(event, iGhostVTWireKey.sessionID)
        guard eventSessionID == lock.withLock({ sessionID }) else { return }

        switch pushed {
        case .output:
            if let data = XPCWire.data(iGhostVTWireKey.data, in: event), !data.isEmpty {
                show(data, sessionID: eventSessionID)
            }
        case .processName:
            emitSessionState(in: event)
        case .sessionTaken:
            guard !takesBackFromStrayAttach(isRefused: false) else { return }
            noteHeldElsewhere(holder: XPCWire.string(iGhostVTWireKey.holder, in: event))
        case .sessionOpened, .sessionReleased:
            break
        case .sessionExit:
            let exitCode = Int32(
                truncatingIfNeeded: xpc_dictionary_get_int64(event, iGhostVTWireKey.exitCode),
            )
            lock.withLock { resumeSessionID = nil }
            onSessionExit?(eventSessionID, exitCode)
            teardown(reason: Self.exitReason(exitCode))
        }
    }

    private func show(_ data: Data, sessionID: UInt64) {
        if !hasLoggedFirstOutput {
            hasLoggedFirstOutput = true
            AppLog.info(.transport, "first output event bytes=\(data.count) session=\(sessionID)")
        }
        emit(.received(data, replay: false))
        outputPosition?.advance(sessionID: sessionID, by: data.count)
        noteOutput(data.count)
    }

    // MARK: - Moving to a better connection

    /// The attached session moving to a better connection to the same host,
    /// which its link dialled (`DaemonLink.offerBetterConnections`) — or,
    /// if that connection fails with the attach out, back to the old one.
    private struct Move {
        let from: DaemonLink
        let to: DaemonLink
        /// The attach is out on `to`, which is `connection` now.
        var isAttaching = false
        /// Back on the old connection after the new one failed.
        var isReturning = false
        /// The output offset the attach went out with.
        var attachOffset: UInt64?
        /// The tab ended, its detach or close held for the move.
        var isEnding = false
        /// Output the old connection carried while it confirmed.
        var confirmOutputByteCount = 0
        /// The shell's exit, reported on the old connection after the
        /// attach left on the new one.
        var exitCode: Int32?
    }

    /// Confined to `queue`, as are the properties below.
    private var move: Move?
    private var moveGeneration = 0
    /// When the attach out runs out of time, in system uptime; it waits
    /// while receiving is paused.
    private var moveAttachDeadline: TimeInterval = 0
    private var movePausedAt: TimeInterval?
    /// What needs the attached link, held while a move is under way and run
    /// in order once it ends.
    private var heldForMove: [() -> Void] = []
    /// Output received lately, in half-second buckets (`noteOutput`).
    private var outputBucketStart: TimeInterval = 0
    private var outputBucketByteCount = 0
    private var previousOutputBucketByteCount = 0
    /// For the old connection to confirm that what was sent on it reached
    /// the session; past it the session stays.
    private static let moveConfirmLimit: TimeInterval = 3
    /// For an attach during a move; past it the session goes back, or the
    /// tab reconnects.
    private static let moveAttachLimit: TimeInterval = 5
    /// A session moves only while its output is light: a host continues
    /// from what the tab shows only within its last 256 KiB
    /// (`iGhostVTProtocol.sessionReplayByteCount`), and heavy output keeps
    /// far more than that on its way. Output that turns heavy only after the
    /// old connection confirmed — more than 256 KiB before the attach lands,
    /// a relay one-way trip and a direct one later — is rebuilt, as on any
    /// reattach: the screen is whole, the history between is not.
    private static let quietOutputByteCount = 32 * 1024

    /// The connection a session moves from still brings output until the
    /// move lands. A paused connection cannot read the attach's answer
    /// either, so the attach's time stands still while it is paused.
    private func applyReceivingPausedToMove() {
        guard let move, move.isAttaching, let sessionID = lock.withLock({ self.sessionID }) else { return }
        let isPaused = lock.withLock { isReceivingPaused }
        if !move.isReturning {
            move.from.setReceivingPaused(isPaused)
        }
        // Again: a pause may reach it after `readOnIfEnding` ended that pause.
        move.to.setReceivingPaused(isPaused)
        let now = ProcessInfo.processInfo.systemUptime
        if isPaused {
            movePausedAt = movePausedAt ?? now
            readOnIfEnding()
        } else if let pausedAt = movePausedAt {
            movePausedAt = nil
            moveAttachDeadline += now - pausedAt
            armMoveAttachLimit(sessionID: sessionID, generation: moveGeneration)
        }
    }

    /// The tab ends while its attach is out: the end follows the attach's
    /// answer, behind what was typed before it, on the connection that has
    /// the session by then. A paused connection cannot read that answer, and
    /// nothing resumes a tab that is gone, so it reads on.
    private func endDuringMove() {
        guard move?.isAttaching == true else { return }
        move?.isEnding = true
        readOnIfEnding()
    }

    private func readOnIfEnding() {
        guard let move, move.isAttaching, move.isEnding, lock.withLock({ isReceivingPaused }) else { return }
        AppLog.info(.transport, "the tab ends while it is paused; reading on until the move is over")
        setReceivingPaused(false)
    }

    private func armMoveAttachLimit(sessionID: UInt64, generation: Int) {
        let delay = max(0, moveAttachDeadline - ProcessInfo.processInfo.systemUptime)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, generation == moveGeneration, !lock.withLock({ self.isReceivingPaused }) else { return }
            guard ProcessInfo.processInfo.systemUptime >= moveAttachDeadline else {
                armMoveAttachLimit(sessionID: sessionID, generation: generation)
                return
            }
            moveFailed(sessionID: sessionID, "no answer to the attach in \(Int(Self.moveAttachLimit)) s")
        }
    }

    private func afterMove(_ work: @escaping () -> Void) {
        guard move != nil else {
            work()
            return
        }
        heldForMove.append(work)
    }

    private func runHeldForMove() {
        let held = heldForMove
        heldForMove = []
        for work in held {
            work()
        }
    }

    private func noteOutput(_ byteCount: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - outputBucketStart >= 0.5 {
            previousOutputBucketByteCount = now - outputBucketStart < 1 ? outputBucketByteCount : 0
            outputBucketByteCount = 0
            outputBucketStart = now
        }
        outputBucketByteCount += byteCount
        if move?.isAttaching == false {
            move?.confirmOutputByteCount += byteCount
        }
    }

    /// Output in the last half second to second.
    private var recentOutputByteCount: Int {
        let age = ProcessInfo.processInfo.systemUptime - outputBucketStart
        return age < 1 ? outputBucketByteCount + previousOutputBucketByteCount : 0
    }

    private func offerMoves(on link: DaemonLink) {
        link.offerBetterConnections { [weak self, weak link] in
            guard let self, let link else { return }
            moveOver(from: link)
        }
    }

    /// Moves the session without a reconnect the tab would show. First the
    /// old connection asks the session for its list: the answer comes back
    /// through the same queues as every keystroke sent before it, so all of
    /// them have reached the session — one still on its way when the
    /// session moved would be refused. Then a hello and an attach from the
    /// output already shown go over the new connection. What the tab sends
    /// meanwhile waits, and follows the attach.
    private func moveOver(from link: DaemonLink) {
        let (current, sessionID, isPaused) = lock.withLock { (connection, self.sessionID, isReceivingPaused) }
        guard move == nil, link === current, let sessionID, deferredEnd == nil, !isAwaitingHello, !isPaused,
              outputPosition?.offset(in: sessionID) != nil
        else { return }
        guard recentOutputByteCount <= Self.quietOutputByteCount else {
            AppLog.info(.transport, "session \(sessionID): output is heavy; not moving now")
            return
        }
        guard let fresh = link.takeReplacement() else { return }
        move = Move(from: link, to: fresh)
        moveGeneration &+= 1
        let generation = moveGeneration
        AppLog.info(.transport, "session \(sessionID): moving to a better connection")
        link.send(XPCWire.message(.listSessions)) { [weak self] reply in
            // An empty reply is a link lost: its `.lost` follows.
            guard let self, generation == moveGeneration,
                  XPCWire.validReplyCode(of: reply) == .success else { return }
            confirmed(sessionID: sessionID)
        }
        queue.asyncAfter(deadline: .now() + Self.moveConfirmLimit) { [weak self] in
            guard let self, generation == moveGeneration else { return }
            stay(sessionID: sessionID, "the old connection did not confirm in time")
        }
    }

    /// Before the attach leaves: the session stays where it is, and what
    /// waited goes over the old connection.
    private func stay(sessionID: UInt64, _ why: String) {
        guard let move, !move.isAttaching else { return }
        self.move = nil
        moveGeneration &+= 1
        AppLog.info(.transport, "session \(sessionID): \(why); staying on the old connection")
        move.to.cancel()
        runHeldForMove()
    }

    private func confirmed(sessionID: UInt64) {
        guard var move, !move.isAttaching else { return }
        guard move.to.isLive else {
            stay(sessionID: sessionID, "the new connection closed")
            return
        }
        guard move.confirmOutputByteCount <= Self.quietOutputByteCount else {
            stay(sessionID: sessionID, "output turned heavy")
            return
        }
        move.isAttaching = true
        self.move = move
        let fresh = move.to
        lock.withLock { connection = fresh }
        fresh.activate { [weak self, weak fresh] event in
            self?.handle(event, from: fresh)
        }
        if lock.withLock({ isReceivingPaused }) {
            fresh.setReceivingPaused(true)
        }
        // The attach's reply says whether both worked: a host that refuses
        // the hello closes the connection, and the attach gets nothing back.
        fresh.send(XPCWire.message(.hello)) { _ in }
        attachMoving(sessionID: sessionID, over: fresh)
    }

    /// From the output already shown; the host continues from there.
    private func attachMoving(sessionID: UInt64, over link: DaemonLink) {
        moveGeneration &+= 1
        let generation = moveGeneration
        noteAttachSent()
        let attach = XPCWire.message(.attachSession, sessionID: sessionID)
        let shown = outputPosition?.offset(in: sessionID)
        if let shown {
            xpc_dictionary_set_uint64(attach, iGhostVTWireKey.outputOffset, shown)
        }
        move?.attachOffset = shown
        link.send(attach) { [weak self] reply in
            guard let self, generation == moveGeneration else { return }
            noteAttachAnswered(by: reply)
            attachedMoving(reply, sessionID: sessionID)
        }
        let now = ProcessInfo.processInfo.systemUptime
        moveAttachDeadline = now + Self.moveAttachLimit
        movePausedAt = lock.withLock { isReceivingPaused } ? now : nil
        armMoveAttachLimit(sessionID: sessionID, generation: generation)
    }

    private func attachedMoving(_ reply: xpc_object_t, sessionID: UInt64) {
        guard let move, move.isAttaching else { return }
        switch XPCWire.replyCode(of: reply) {
        case .success:
            break
        case .unknownSession where !move.isReturning:
            // The shell ended meanwhile. The old connection was told how,
            // ahead of its own answer to an attach.
            moveFailed(sessionID: sessionID, "the session ended")
            return
        case .unknownSession:
            self.move = nil
            moveGeneration &+= 1
            move.from.cancel()
            let exitCode = move.exitCode ?? 0
            lock.withLock { resumeSessionID = nil }
            onSessionExit?(sessionID, exitCode)
            teardown(reason: Self.exitReason(exitCode))
            return
        case .sessionBusy:
            self.move = nil
            moveGeneration &+= 1
            move.from.cancel()
            if takesBackFromStrayAttach(isRefused: true) {
                runHeldForMove()
            } else {
                noteHeldElsewhere(holder: XPCWire.string(iGhostVTWireKey.holder, in: reply))
            }
            return
        case let code:
            moveFailed(sessionID: sessionID, "the attach failed (\(code.rawValue))")
            return
        }
        self.move = nil
        moveGeneration &+= 1
        move.from.cancel()
        if xpc_dictionary_get_bool(reply, iGhostVTWireKey.outputResumed) {
            let columns = Int(xpc_dictionary_get_uint64(reply, iGhostVTWireKey.columns))
            let rows = Int(xpc_dictionary_get_uint64(reply, iGhostVTWireKey.rows))
            appliedViewport = columns > 0 && rows > 0 ? (columns, rows) : nil
            emitSessionState(in: reply)
            // From the attach's offset, less what the old connection showed
            // since.
            var missed = XPCWire.data(iGhostVTWireKey.data, in: reply) ?? Data()
            if let attachOffset = move.attachOffset, let shown = outputPosition?.offset(in: sessionID),
               shown > attachOffset
            {
                missed = missed.dropFirst(Int(clamping: shown - attachOffset))
            }
            AppLog.info(
                .transport,
                "session \(sessionID) \(move.isReturning ? "back on the old connection" : "moved"): \(missed.count) byte(s) missed",
            )
            if !missed.isEmpty {
                emit(.received(Data(missed), replay: false))
            }
            outputPosition?.set(sessionID: sessionID, offset: Self.uint64(iGhostVTWireKey.outputOffset, in: reply))
            offerMoves(on: move.to)
        } else {
            // The host could not go on from what this tab shows after all:
            // the session is rebuilt, as on any reattach.
            applyAttached(reply, sessionID: sessionID)
        }
        if let latestViewport, let link = attachedLink() {
            sendResize(columns: latestViewport.columns, rows: latestViewport.rows, over: link)
        }
        runHeldForMove()
    }

    /// The attach did not go through on the new connection: back to the old
    /// one, which the session is still on or quietly comes back to. If that
    /// fails too, the tab reconnects as after any lost link.
    private func moveFailed(sessionID: UInt64, _ why: String) {
        guard let move, move.isAttaching else { return }
        guard !move.isReturning, move.from.isLive else {
            AppLog.warning(.transport, "session \(sessionID): moving failed, \(why); reconnecting")
            guard dropConnection() else { return }
            emit(.state(.interrupted(
                reason: String(localized: "The terminal connection was interrupted. Try again."),
            )))
            return
        }
        if move.isEnding, isAskedForByAnother(sessionID) {
            // The old connection may have it until that tab's attach lands,
            // so it is told of the end; it is ignored once it has lost it.
            AppLog.warning(.transport, "session \(sessionID): moving failed, \(why); leaving it to the tab that opened it since")
            self.move = nil
            moveGeneration &+= 1
            lock.withLock { connection = move.from }
            move.to.cancel()
            runHeldForMove()
            return
        }
        AppLog.warning(.transport, "session \(sessionID): moving failed, \(why); going back to the old connection")
        let back = Move(
            from: move.to,
            to: move.from,
            isAttaching: true,
            isReturning: true,
            isEnding: move.isEnding,
            exitCode: move.exitCode,
        )
        self.move = back
        move.to.cancel()
        let isPaused = lock.withLock {
            connection = back.to
            return isReceivingPaused
        }
        back.to.setReceivingPaused(isPaused)
        attachMoving(sessionID: sessionID, over: back.to)
    }

    /// A detach or close asked for while the old connection confirms: the
    /// session stays, and the end goes out on it at once.
    private func stayToEnd() {
        guard let move, !move.isAttaching, let sessionID = lock.withLock({ self.sessionID }) else { return }
        stay(sessionID: sessionID, "the tab is ending")
    }

    private static func output(in event: xpc_object_t, sessionID: UInt64) -> Data? {
        guard xpc_get_type(event) == iGhostVTXPC.typeDictionary,
              xpc_dictionary_get_uint64(event, iGhostVTWireKey.version) == iGhostVTProtocol.version,
              xpc_dictionary_get_uint64(event, iGhostVTWireKey.event) == iGhostVTEvent.output.rawValue,
              xpc_dictionary_get_uint64(event, iGhostVTWireKey.sessionID) == sessionID,
              let data = XPCWire.data(iGhostVTWireKey.data, in: event), !data.isEmpty
        else { return nil }
        return data
    }

    private static func exitCode(in event: xpc_object_t, sessionID: UInt64?) -> Int32? {
        guard let sessionID, xpc_get_type(event) == iGhostVTXPC.typeDictionary,
              xpc_dictionary_get_uint64(event, iGhostVTWireKey.event) == iGhostVTEvent.sessionExit.rawValue,
              xpc_dictionary_get_uint64(event, iGhostVTWireKey.sessionID) == sessionID
        else { return nil }
        return Int32(truncatingIfNeeded: xpc_dictionary_get_int64(event, iGhostVTWireKey.exitCode))
    }

    private static func exitReason(_ exitCode: Int32) -> String {
        exitCode == 0
            ? String(localized: "The shell exited.")
            : String.localizedStringWithFormat(
                NSLocalizedString(
                    "The shell exited with status %lld.",
                    comment: "Why a terminal stopped; %lld is the process exit status",
                ),
                Int(exitCode),
            )
    }

    private func noteHeldElsewhere(holder: String?) {
        guard dropConnection() else { return }
        emit(.state(.heldElsewhere(holder: holder ?? endpoint.remoteHostName)))
    }

    private func teardown(reason: String?) {
        guard dropConnection() else { return }
        emit(.state(.disconnected(reason: reason)))
    }

    @discardableResult
    private func dropConnection() -> Bool {
        let (connection, standby): (DaemonLink?, DaemonLink?) = lock.withLock {
            defer {
                self.connection = nil
                self.standby = nil
                self.sessionID = nil
            }
            return (self.connection, self.standby)
        }
        standby?.cancel()
        if let move {
            self.move = nil
            moveGeneration &+= 1
            move.from.cancel()
            move.to.cancel()
        }
        // Held for a move this ends: run once the caller is done, with no
        // session attached — input is dropped as on any lost link, a close
        // still reaches the host (`closeSession`).
        if !heldForMove.isEmpty {
            let held = heldForMove
            heldForMove = []
            queue.async {
                for work in held {
                    work()
                }
            }
        }
        appliedViewport = nil
        deferredEnd = nil
        retainedForDeferredEnd = nil
        guard let connection else { return false }
        connection.cancel()
        return true
    }

    private func attachedLink() -> (connection: DaemonLink, sessionID: UInt64)? {
        lock.withLock {
            guard let connection = self.connection,
                  let sessionID = self.sessionID else { return nil }
            return (connection, sessionID)
        }
    }

    // MARK: - Wire helpers

    private func emit(_ event: TerminalTransportEvent) {
        onEvent?(event)
    }

    private func emitSessionState(in dictionary: xpc_object_t) {
        if let name = XPCWire.string(iGhostVTWireKey.processName, in: dictionary) {
            let isShell = xpc_dictionary_get_bool(dictionary, iGhostVTWireKey.foregroundIsShell)
            emit(.processName(name, isShell: isShell))
        }
        if let path = XPCWire.string(iGhostVTWireKey.currentDirectory, in: dictionary) {
            emit(.currentDirectory(TerminalDirectory(
                path: path,
                display: XPCWire.string(iGhostVTWireKey.displayDirectory, in: dictionary),
            )))
        }
    }

    private func emitSessionAttributes(in reply: xpc_object_t, isResumed: Bool) {
        guard let dictionary = xpc_dictionary_get_value(reply, iGhostVTWireKey.attributes),
              xpc_get_type(dictionary) == iGhostVTXPC.typeDictionary
        else {
            AppLog.error(.transport, "an open or attach reply carried no session attributes")
            return
        }
        var attributes: [String: String] = [:]
        xpc_dictionary_apply(dictionary) { key, value in
            if xpc_get_type(value) == iGhostVTXPC.typeString,
               let string = xpc_string_get_string_ptr(value)
            {
                attributes[String(cString: key)] = String(cString: string)
            }
            return true
        }
        emit(.sessionAttributes(attributes, isResumed: isResumed))
    }

    private static func uint64(_ key: String, in dictionary: xpc_object_t) -> UInt64? {
        guard let value = xpc_dictionary_get_value(dictionary, key),
              xpc_get_type(value) == iGhostVTXPC.typeUInt64 else { return nil }
        return xpc_uint64_get_value(value)
    }

    private static func failureReason(_ reply: xpc_object_t, code: iGhostVTReplyCode) -> String {
        guard let text = XPCWire.string(iGhostVTWireKey.errorMessage, in: reply), !text.isEmpty else {
            return describe(code)
        }
        return text
    }

    private static func describe(_ code: iGhostVTReplyCode) -> String {
        switch code {
        case .success, .operationFailed, .inputBacklog, .invalidRequest:
            String(localized: "Unable to complete this action. Try again.")
        case .unsupportedVersion:
            String(
                localized: "iGhostVT and its terminal helper are different versions. Reinstall iGhostVT to update both.",
            )
        case .handshakeRequired: String(localized: "The terminal connection is not ready. Try again.")
        case .sessionLimitReached: String(localized: "Too many terminals are open. Close one and try again.")
        case .unknownSession: String(localized: "This terminal is no longer available.")
        case .sessionBusy: String(localized: "This terminal is already open in another window.")
        case .spawnFailed: String(localized: "No usable shell was found. Check the default shell in Settings.")
        }
    }
}
