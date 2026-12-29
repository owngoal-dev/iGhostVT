import Combine
import Foundation
import GhosttyTerminal
#if os(iOS) && !targetEnvironment(macCatalyst)
    import UIKit
#endif

/// Bridges a `TerminalTransport` to libghostty's `InMemoryTerminalSession`, handling
/// reconnects, backpressure, ZMODEM/file transfers, and foreground session takeover.
@MainActor
final class TerminalSessionStore: ObservableObject {
    enum Status: Equatable {
        case idle
        case connecting
        case connected
        case failed(String)
        case elsewhere(String?)
    }

    var heldBy: String? {
        if case let .elsewhere(holder) = status {
            return holder
        }
        return nil
    }

    var isHeldElsewhere: Bool {
        if case .elsewhere = status {
            return true
        }
        return false
    }

    @Published private(set) var status: Status = .idle {
        didSet {
            if status == .connected, oldValue != .connected {
                takeoverArmed = false
            }
            claimIfArmed()
        }
    }

    /// Allows at most one automatic takeover per foreground return so two devices cannot tug-of-war.
    private var takeoverArmed = false
    private var takeoverGeneration = 0
    private static let takeoverGrace: UInt64 = 5_000_000_000

    /// Supplies whether this tab's local terminal surface currently presents a dark palette.
    var terminalIsDark: () -> Bool = { AppearancePreference.isDark } {
        didSet {
            refreshDesiredTheme()
        }
    }

    var isFrontTab = false {
        didSet {
            if isFrontTab != oldValue {
                claimIfArmed()
                if isFrontTab {
                    syncThemeReport(force: true)
                }
            }
        }
    }

    /// Suppresses terminal-emitted `CSI ? 997` reports while a scene is backgrounded so UIKit's
    /// dual-appearance app-switcher snapshot passes never send spurious color reports to the PTY.
    func setSuppressingTerminalThemeReports(_ suppressed: Bool) {
        relay.setSuppressingTerminalThemeReports(suppressed)
    }

    /// Updates the relay's cached local polarity synchronously so any `CSI ? 997` report emitted
    /// by libghostty during an appearance transition or `CSI ? 996 n` query matches this tab's palette.
    func refreshDesiredTheme() {
        relay.setDesiredTheme(isDark: terminalIsDark())
    }

    /// Synchronizes DEC mode 2031 (`CSI ? 997 ; 1|2 n`) with the local terminal's dark/light palette.
    /// When `force` is true and an active mode-2031 program (not an idle shell or an unrelated program started
    /// after a crashed TUI) is running, resends even if the last reported polarity already matches.
    func syncThemeReport(force: Bool = false) {
        let isDark = terminalIsDark()
        relay.setDesiredTheme(isDark: isDark)
        guard themeReports.isEnabled else { return }
        relay.sendThemeReport(
            isDark: isDark,
            force: force && !isShellInForeground && themeReports.allowsForcedSync
        )
    }

    func armForegroundTakeover() {
        takeoverArmed = true
        takeoverGeneration &+= 1
        claimIfArmed()
    }

    private func claimIfArmed() {
        guard takeoverArmed, isFrontTab else { return }
        switch status {
        case let .elsewhere(holder?):
            takeoverArmed = false
            AppLog.info(.session, "back in the foreground: taking the session from \(holder)")
            // Defer out of `status.didSet` because `takeOver()` mutates `status`.
            Task { @MainActor [weak self] in
                guard let self, case .elsewhere = status else { return }
                takeOver()
            }
        case .elsewhere(nil):
            takeoverArmed = false
        case .connected:
            let generation = takeoverGeneration
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: Self.takeoverGrace)
                guard let self, takeoverGeneration == generation, isFrontTab, status == .connected else { return }
                takeoverArmed = false
            }
        case .idle, .connecting, .failed:
            break
        }
    }

    var hasFailed: Bool {
        if case .failed = status {
            return true
        }
        return false
    }

    @Published private(set) var processExitStatus: Int32?
    @Published private(set) var inferredTitle: String = ""
    @Published private(set) var processName: String = ""
    @Published private(set) var isShellInForeground = false
    @Published private(set) var currentDirectory: TerminalDirectory?
    @Published private(set) var isAwaitingFirstOutput = false
    @Published private(set) var isPasteTruncated = false

    private var pasteNoticeGeneration: UInt64 = 0
    private static let pasteNoticeDuration: UInt64 = 4_000_000_000
    private var hasReceivedOutput = false
    private var firstOutputGeneration: UInt64 = 0
    private static let firstOutputGrace: UInt64 = 1_000_000_000

    @Published private(set) var zmodemTransfer: ZmodemTransferInfo? {
        didSet {
            TransferKeepAwake.update(self, isTransferring: zmodemTransfer?.phase == .active)
        }
    }

    var isIdleAtPrompt: Bool {
        Self.isIdleAtPrompt(status: status, isShellInForeground: isShellInForeground)
    }

    /// Evaluates an emitted `(status, isShellInForeground)` pair before `@Published` writes take effect.
    static func isIdleAtPrompt(status: Status, isShellInForeground: Bool) -> Bool {
        status == .connected && isShellInForeground
    }

    let session: InMemoryTerminalSession
    private let relay = TransportRelay()
    private let clipboardReads = ClipboardReads()
    private let titleTracker = CommandTitleTracker()
    private var zmodemEngine: ZmodemEngine?
    private var hasAutoConnected = false
    private var isSceneActive = false
    private let makeTransport: () -> TerminalTransport
    var recentDirectoryHostID: String?
    var reconnectsPatiently = false
    private var reconnectStartedAt: Date?
    private static let patientReconnectWindow: TimeInterval = 60

    /// Stay below libghostty's 1 MiB detached-surface buffer cap so output pauses instead of dropping mid-sequence.
    private static let outputBacklogHighWater = 512 * 1024
    private static let outputBacklogLowWater = 128 * 1024

    private var reconnectAttempt = 0
    private var reconnectGeneration: UInt64 = 0
    /// Counts connects. An event that reaches the main actor after the next
    /// one is a replaced connection's, and says nothing about the tab's own.
    private var connectionGeneration: UInt64 = 0
    /// When a reattach over the replacement the lost link dialled began;
    /// nil once the transport reports anything but `.connecting`.
    private var reattachingInPlaceSince: Date?
    /// A reattach over a connection that is already through takes a round
    /// trip; one still going after this gets no more shelter from the hooks.
    private static let inPlaceReattachGrace: TimeInterval = 3

    /// The network and foreground hooks leave a reattach over the lost
    /// link's replacement be for a moment rather than start over on a fresh
    /// connection.
    private var isReattachingInPlace: Bool {
        reattachingInPlaceSince.map { Date().timeIntervalSince($0) < Self.inPlaceReattachGrace } ?? false
    }
    private static let reconnectAttemptLimit = 5
    private static let reconnectDelay: UInt64 = 1_000_000_000

    var onSessionAttributes: ((_ attributes: [String: String], _ isResumed: Bool) -> Void)?

    func setSessionAttributes(_ attributes: [String: String]) -> Bool {
        guard status == .connected, let transport = relay.transport else { return false }
        transport.setSessionAttributes(attributes)
        return true
    }

    var activeTransport: TerminalTransport? {
        relay.transport
    }

    var endpointDescription: String {
        relay.transport?.endpointDescription ?? String(localized: "Terminal")
    }

    init(makeTransport: @escaping () -> TerminalTransport) {
        self.makeTransport = makeTransport
        relay.setDesiredTheme(isDark: terminalIsDark())

        let relay = relay
        let titleTracker = titleTracker
        let clipboardReads = clipboardReads
        session = InMemoryTerminalSession(
            write: { data in
                relay.send(data)
                titleTracker.consume(data)
                clipboardReads.noteSent(data)
            },
            resize: { viewport in
                AppLog.info(.session, "surface reported viewport \(viewport.columns)x\(viewport.rows)")
                relay.updateViewport(
                    columns: Int(viewport.columns),
                    rows: Int(viewport.rows),
                )
            },
            suppressesPixelOnlyResizes: true,
        )
        session.setOutputBacklogHandler(
            highWater: Self.outputBacklogHighWater,
            lowWater: Self.outputBacklogLowWater,
        ) { isBacklogged in
            AppLog.info(
                .session,
                isBacklogged
                    ? "output backlog past the mark: holding the transport"
                    : "output backlog drained: taking output again"
            )
            relay.setReceivingPaused(isBacklogged)
        }
        relay.onFirstViewport = { [weak self] in
            Task { @MainActor [weak self] in
                self?.connectWhenReady()
            }
        }
        titleTracker.onCommand = { [weak self] command in
            Task { @MainActor [weak self] in
                self?.offerInferredTitle(command)
            }
        }
    }

    /// Only accept commands echoed visibly in the viewport so passwords never become tab titles.
    private func offerInferredTitle(_ command: String) {
        guard let screen = session.readViewportText(), screen.contains(command) else { return }
        inferredTitle = command
    }

    func noteSceneActive() {
        guard !isSceneActive else { return }
        isSceneActive = true
        AppLog.info(.session, "scene active; hasViewport=\(relay.hasViewport) autoConnected=\(hasAutoConnected)")
        connectWhenReady()
    }

    /// Waits for both scene activation and first viewport so shells don't spawn at transient launch sizes.
    private func connectWhenReady() {
        guard !hasAutoConnected, isSceneActive, relay.hasViewport else { return }
        hasAutoConnected = true
        connect()
    }

    func noteProcessExit(status: Int32) {
        processExitStatus = status
    }

    var takesOverOnFirstConnect = false
    /// Until the host answers, so a connection lost before that takes over
    /// when it is tried again. Not past `patientReconnectWindow`: by then the
    /// session may be in use where it is.
    private var takeoverAskedAt: Date?

    func noteHolder(_ holder: String) {
        if isHeldElsewhere {
            status = .elsewhere(holder)
        }
    }

    var onHeldElsewhere: (() -> Void)?

    func takeOver() {
        connect(takingOver: true)
    }

    func connect(takingOver: Bool = false) {
        connect(takingOver: takingOver, reusing: nil)
    }

    /// `reused`: the transport whose link was just lost, reattaching over
    /// the replacement that link dialled (`canReconnectInPlace`).
    private func connect(takingOver: Bool, reusing reused: TerminalTransport?) {
        if takingOver || takesOverOnFirstConnect {
            takeoverAskedAt = Date()
        }
        takesOverOnFirstConnect = false
        let takingOver = takeoverAskedAt.map { Date().timeIntervalSince($0) < Self.patientReconnectWindow } ?? false
        reconnectGeneration &+= 1
        connectionGeneration &+= 1
        let generation = connectionGeneration
        processExitStatus = nil
        titleTracker.reset()
        let inPlace = reused.flatMap { $0.canReconnectInPlace ? $0 : nil }
        reattachingInPlaceSince = inPlace.map { _ in Date() }
        let transport = inPlace ?? makeTransport()
        AppLog.info(
            .session,
            "connecting via \(transport.endpointDescription) sceneActive=\(isSceneActive) hasViewport=\(relay.hasViewport)",
        )
        let transferCutByLink = transferCutByLink
        let downloadKeptAcrossLink = downloadKeptAcrossLink
        let deliverOutput = makeOutputSink()
        let outputSignal = outputSignal
        let themeReports = themeReports
        let engine = downloadKeptAcrossLink.take() ? (zmodemEngine ?? makeZmodemEngine()) : makeZmodemEngine()
        zmodemEngine = engine
        if transferCutByLink.take() {
            engine?.discardInterruptedTransfer()
        }
        AppLog.info(
            .zmodem,
            "connect: zmodem engine \(engine == nil ? "OFF" : "ON") (setting=\(ZmodemSetting.isEnabled))"
        )
        let transportID = ObjectIdentifier(transport)
        // Keep `relay` and `engine` weak so `transport.onEvent` cannot outlive teardown or retain-cycle through `relay`.
        transport.onEvent = { [weak self, weak relay, weak engine] event in
            // Feed received output straight into `session` on the transport queue to preserve order and avoid unbounded main-actor Tasks.
            if case let .received(data, replay) = event {
                let update = themeReports.feed(data, replacingState: replay)
                if update.didDisable || update.didEnable || (replay && !update.isEnabled) {
                    relay?.resetThemeReportState(for: transportID)
                }
                if !replay, update.didEnable {
                    relay?.sendDesiredThemeReport(for: transportID)
                }
                if let engine, !replay {
                    engine.ingest(data)
                } else {
                    var data = data
                    if replay {
                        let stripped = ZmodemStreamScanner.strip([UInt8](data))
                        if stripped.removed {
                            AppLog.info(
                                .zmodem,
                                "replay: \(data.count - stripped.bytes.count) bytes of a transfer left out"
                            )
                            data = Data(stripped.bytes)
                        }
                    }
                    deliverOutput(data)
                }
                return
            }
            switch event {
            case .state(.disconnected), .state(.interrupted):
                switch engine?.suspendForLostLink() {
                case .suspended:
                    downloadKeptAcrossLink.set()
                case .abandoned:
                    transferCutByLink.set()
                    Task { @MainActor [weak self] in
                        self?.finishUpload(
                            .failed(String(localized: "The connection dropped, so the transfer was cancelled."))
                        )
                    }
                case .idle, nil:
                    break
                }
            case let .processName(_, isShell):
                if relay?.isCurrent(transportID) == true {
                    themeReports.noteProcess(isShell: isShell)
                }
            case let .sessionResumed(resumed):
                if resumed {
                    engine?.resume()
                } else {
                    engine?.abandonSuspended()
                    if relay?.isCurrent(transportID) == true {
                        themeReports.reset()
                        relay?.resetThemeReportState(for: transportID)
                    }
                }
            case .attachSettled:
                relay?.resetThemeReportState(for: transportID)
                if relay?.isCurrent(transportID) == true, themeReports.isEnabled {
                    Task { @MainActor [weak self] in
                        guard let self, connectionGeneration == generation else { return }
                        syncThemeReport(force: true)
                    }
                }
            case .transferUnderway:
                engine?.discardForeignTransfer()
            case .state(.heldElsewhere):
                engine?.reset()
            default:
                break
            }
            // Replay latest viewport on the transport queue before hopping to main so a stale main-actor size cannot win.
            switch event {
            case .state(.connecting):
                relay?.setConnected(false, for: transportID)
            case .state(.connected):
                relay?.setConnected(true, for: transportID)
                if relay?.isCurrent(transportID) == true {
                    relay?.resendLatestViewport()
                    relay?.endHoldingInput(sendsInput: true)
                }
            case .state(.interrupted):
                relay?.setConnected(false, for: transportID)
                relay?.resetThemeReportState(for: transportID)
            case .state(.heldElsewhere), .state(.disconnected):
                relay?.setConnected(false, for: transportID)
                relay?.resetThemeReportState(for: transportID)
                if relay?.isCurrent(transportID) == true {
                    relay?.endHoldingInput(sendsInput: false)
                }
            default:
                break
            }
            // Release hop claim so post-state output schedules a fresh main-actor notification after `handle(event)`.
            if case .state = event {
                outputSignal.releaseHop()
            }
            Task { @MainActor [weak self] in
                guard let self, connectionGeneration == generation else { return }
                handle(event)
            }
        }
        relay.transport = transport
        transport.connect(takingOver: takingOver)
    }

    func noteClipboardRead() {
        clipboardReads.noteAsked()
    }

    /// Before the session is let go: a program that asked for the clipboard would wait for good. The terminal answers
    /// from its own thread, after the request has been denied.
    func deliverClipboardAnswers(until deadline: Date) {
        guard clipboardReads.waitUntilAnswered(until: deadline), let transport = relay.transport else { return }
        let arrived = DispatchSemaphore(value: 0)
        transport.flush { arrived.signal() }
        _ = arrived.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow))
    }

    func disconnect() {
        reconnectGeneration &+= 1
        connectionGeneration &+= 1
        reconnectAttempt = 0
        takeoverAskedAt = nil
        zmodemEngine?.reset()
        _ = downloadKeptAcrossLink.take()
        TransferKeepAwake.update(self, isTransferring: false)
        let previous = relay.transport
        relay.transport = nil
        previous?.disconnect()
        relay.endHoldingInput(sendsInput: false)
        status = .idle
    }

    func cancelZmodemTransfer() {
        if let fileUpload {
            fileUpload.cancel()
            return
        }
        zmodemEngine?.cancel()
    }

    private let transferCutByLink = OnceFlag()
    private let themeReports = ThemeReportTracker()
    private let downloadKeptAcrossLink = OnceFlag()
    private var fileUpload: Task<[String?], Never>?

    func uploadDroppedFiles(_ files: [URL], to endpoint: DaemonEndpoint) async -> [String?] {
        guard fileUpload == nil, zmodemTransfer.map({ $0.phase != .active }) ?? true else {
            AppLog.warning(.drop, "drop upload refused: another transfer is on screen")
            return files.map { _ in nil }
        }
        let display = files.count == 1 ? files[0].lastPathComponent : String(localized: "\(files.count) files")
        let start = ZmodemTransferInfo(direction: .upload, name: display, transferred: 0, total: nil)
        zmodemTransfer = start
        let throttle = UploadProgressThrottle { [weak self] sent in
            guard let self, var info = zmodemTransfer, info.phase == .active else { return }
            info.transferred = sent
            zmodemTransfer = info
        }
        let task = Task { [weak self] () -> [String?] in
            if self?.status != .connected {
                self?.zmodemTransfer?.isWaitingForConnection = true
                guard await self?.waitUntilConnected() == true else {
                    if !Task.isCancelled {
                        self?.finishUpload(.failed(String(localized: "The terminal did not connect.")))
                    }
                    return files.map { _ in nil }
                }
                self?.zmodemTransfer?.isWaitingForConnection = false
            }
            let archives = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: archives) }
            let sources: [URL]
            do {
                sources = try await FolderArchive.replacingFolders(in: files, archivingIn: archives)
            } catch {
                AppLog.error(.drop, "archiving a folder to upload failed: \(error)")
                if !Task.isCancelled {
                    self?.finishUpload(.failed(error.localizedDescription))
                }
                return files.map { _ in nil }
            }
            let sizes = sources.map { url in
                ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.uint64Value
            }
            self?.zmodemTransfer?.total = sizes.reduce(0) { $0 + ($1 ?? 0) }
            var paths: [String?] = []
            var base: UInt64 = 0
            for (file, size) in zip(sources, sizes) {
                guard !Task.isCancelled, let size else {
                    paths.append(nil)
                    continue
                }
                let upload = DaemonFileUpload(
                    endpoint: endpoint,
                    file: file,
                    name: file.lastPathComponent,
                    size: size,
                ) { [base] held in
                    throttle.note(base + held)
                }
                do {
                    try await paths.append(upload.run())
                } catch is CancellationError {
                    paths.append(nil)
                } catch {
                    AppLog.error(.drop, "upload of \(file.lastPathComponent) failed: \(error)")
                    self?.finishUpload(.failed(error.localizedDescription))
                    return paths + Array(repeating: nil, count: files.count - paths.count)
                }
                base += size
            }
            return paths
        }
        fileUpload = task
        let paths = await task.value
        fileUpload = nil
        if task.isCancelled {
            finishUpload(.cancelled)
            return files.map { _ in nil }
        }
        if zmodemTransfer?.phase == .active {
            finishUpload(.done)
        }
        return paths
    }

    var viewportColumns: Int? {
        relay.columns
    }

    func waitUntilConnected() async -> Bool {
        for await status in $status.values {
            if Task.isCancelled {
                return false
            }
            switch status {
            case .connected: return true
            case .failed, .elsewhere: return false
            case .idle, .connecting: continue
            }
        }
        return false
    }

    private func finishUpload(_ phase: ZmodemTransferPhase) {
        guard var info = zmodemTransfer, info.phase == .active else { return }
        info.isWaitingForConnection = false
        info.phase = phase
        if phase == .done, let total = info.total {
            info.transferred = total
        }
        showTransientNotice(info, durationNanoseconds: phase == .done ? 2_000_000_000 : 5_000_000_000)
    }

    private func showZmodemSaved(name: String, count: Int) {
        guard zmodemTransfer == nil else { return }
        let display = count > 1 ? String(localized: "\(count) files") : name
        let notice = ZmodemTransferInfo(direction: .download, name: display, transferred: 0, total: nil, phase: .done)
        showTransientNotice(notice, durationNanoseconds: 3_000_000_000)
    }

    private func showTransientNotice(_ notice: ZmodemTransferInfo, durationNanoseconds: UInt64) {
        zmodemTransfer = notice
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: durationNanoseconds)
            if self?.zmodemTransfer == notice {
                self?.zmodemTransfer = nil
            }
        }
    }

    private func makeOutputSink() -> @Sendable (Data) -> Void {
        let session = session
        let outputSignal = outputSignal
        return { [weak self] data in
            session.receive(data)
            if outputSignal.noteChunk(byteCount: data.count) {
                Task { @MainActor [weak self] in
                    self?.noteReceived()
                }
            }
        }
    }

    private func makeZmodemEngine() -> ZmodemEngine? {
        guard ZmodemSetting.isEnabled else { return nil }
        let relay = relay
        let deliverOutput = makeOutputSink()
        return ZmodemEngine(
            sink: { bytes in relay.send(Data(bytes)) },
            passthrough: { bytes in
                deliverOutput(Data(bytes))
            },
            makeWriter: { [weak self] in
                let store = self
                return ZmodemFileBridge.makeReceiveWriter(onSaved: { name, count in
                    Task { @MainActor in store?.showZmodemSaved(name: name, count: count) }
                })
            },
            requestSource: { completion in
                Task { @MainActor in ZmodemFileBridge.requestUploadSource(completion) }
            },
            onState: { [weak self] info in
                Task { @MainActor [weak self] in self?.zmodemTransfer = info }
            },
        )
    }

    private let outputSignal = OutputSignal()
    private var notedChunks = 0

    /// Whether the terminal has been sent anything to show, by this connection or one before it.
    var hasOutput: Bool {
        notedChunks > 0
    }

    private func noteReceived() {
        let (chunks, bytes) = outputSignal.drain()
        let previous = notedChunks
        notedChunks += chunks
        if previous < 5 || previous / 50 != notedChunks / 50 {
            AppLog.verbose(.session, "received \(chunks) chunk(s), \(bytes) bytes (#\(notedChunks)) status=\(status)")
        }
        noteOutput()
    }

    private func handle(_ event: TerminalTransportEvent) {
        switch event {
        case .received:
            break
        case let .processName(name, isShell):
            processName = name
            isShellInForeground = isShell
        case let .currentDirectory(directory):
            currentDirectory = directory
            RecentDirectoryStore.shared.record(directory, onHost: recentDirectoryHostID)
        case let .sessionAttributes(attributes, isResumed):
            onSessionAttributes?(attributes, isResumed)
        case .inputRefused:
            notePasteTruncated()
        case let .sessionResumed(resumed):
            // Kept while the tab reconnects, so its label does not lose the directory.
            if !resumed {
                currentDirectory = nil
            }
        case .transferUnderway, .attachSettled:
            break
        case let .state(state):
            apply(state)
        }
    }

    private func apply(_ state: TerminalTransportState) {
        if state != .connecting {
            reattachingInPlaceSince = nil
        }
        switch state {
        case .connecting:
            isShellInForeground = false
            clearFirstOutputWait()
            status = .connecting
        case .connected:
            AppLog.info(.session, "connected to \(endpointDescription)")
            status = .connected
            takeoverAskedAt = nil
            reconnectAttempt = 0
            reconnectStartedAt = nil
            awaitFirstOutput()
        case let .interrupted(reason):
            clearFirstOutputWait()
            AppLog.error(.session, "link lost: \(reason ?? "no reason")")
            scheduleReconnect(lastReason: reason)
        case let .heldElsewhere(holder):
            clearFirstOutputWait()
            takeoverAskedAt = nil
            reconnectAttempt = 0
            AppLog.info(.session, "session held elsewhere\(holder.map { " by \($0)" } ?? "")")
            status = .elsewhere(holder)
            onHeldElsewhere?()
        case let .disconnected(reason):
            clearFirstOutputWait()
            AppLog.error(.session, "disconnected: \(reason ?? "no reason")")
            if reconnectAttempt > 0 {
                scheduleReconnect(lastReason: reason)
                return
            }
            status = reason.map { .failed($0) } ?? .idle
            printStatusLine(reason ?? String(localized: "Disconnected."))
        }
    }

    private func scheduleReconnect(lastReason: String?) {
        if reconnectsPatiently, !NetworkPathWatcher.shared.isSatisfied {
            reconnectStartedAt = nil
        }
        let startedAt = reconnectStartedAt ?? Date()
        reconnectStartedAt = startedAt
        let isSpent = reconnectsPatiently
            ? Date().timeIntervalSince(startedAt) > Self.patientReconnectWindow
            : reconnectAttempt >= Self.reconnectAttemptLimit
        guard !isSpent else {
            reconnectAttempt = 0
            reconnectStartedAt = nil
            let reason = lastReason ?? String(
                localized: "Unable to reconnect to the terminal. Try again or close the tab.",
            )
            status = .failed(reason)
            printStatusLine(reason)
            return
        }
        reconnectAttempt += 1
        status = .connecting
        reconnectGeneration &+= 1
        let generation = reconnectGeneration
        // The lost link already dialled a replacement when the network
        // changed under it: reattach over it now. Any other connect drops it.
        let inPlace = relay.transport.flatMap { $0.canReconnectInPlace ? $0 : nil }
        if inPlace != nil {
            reattachingInPlaceSince = Date()
        }
        AppLog.info(
            .session,
            "reconnect attempt \(reconnectAttempt) scheduled\(inPlace != nil ? " now, over the link's replacement" : "")"
        )
        let delay: UInt64 = inPlace != nil
            ? 0
            : reconnectsPatiently ? Self.patientReconnectDelay(attempt: reconnectAttempt) : Self.reconnectDelay
        Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard let self, reconnectGeneration == generation else { return }
            connect(takingOver: false, reusing: inPlace)
        }
    }

    private static func patientReconnectDelay(attempt: Int) -> UInt64 {
        let base = min(5, pow(2, Double(max(0, attempt - 1))))
        return UInt64(base * Double.random(in: 0.8 ... 1.2) * 1_000_000_000)
    }

    func reconnectNowIfWaiting() {
        guard reconnectAttempt > 0, status == .connecting, !isReattachingInPlace else { return }
        connect()
    }

    func reconnectNow() {
        guard reconnectsPatiently else { return }
        if hasFailed {
            guard processExitStatus == nil else { return }
            connect()
            return
        }
        guard reconnectAttempt > 0, status == .connecting else { return }
        reconnectStartedAt = nil
        guard !isReattachingInPlace else { return }
        connect()
    }

    private func awaitFirstOutput() {
        hasReceivedOutput = false
        isAwaitingFirstOutput = false
        firstOutputGeneration &+= 1
        let generation = firstOutputGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.firstOutputGrace)
            guard let self, firstOutputGeneration == generation,
                  status == .connected, !hasReceivedOutput else { return }
            isAwaitingFirstOutput = true
            AppLog.info(
                .session,
                "no output \(Self.firstOutputGrace / 1_000_000) ms after connect; showing the shell pill",
            )
        }
    }

    private func notePasteTruncated() {
        isPasteTruncated = true
        pasteNoticeGeneration &+= 1
        let generation = pasteNoticeGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.pasteNoticeDuration)
            guard let self, pasteNoticeGeneration == generation else { return }
            isPasteTruncated = false
        }
    }

    private func clearFirstOutputWait() {
        firstOutputGeneration &+= 1
        isAwaitingFirstOutput = false
    }

    private func noteOutput() {
        guard !hasReceivedOutput else { return }
        hasReceivedOutput = true
        clearFirstOutputWait()
    }

    /// Leads with bare `\r` (not `\r\n`) so consecutive lines don't insert blank rows.
    private func printStatusLine(_ message: String) {
        noteOutput()
        session.receive("\r\u{1b}[2m[\(AppEdition.displayName)] \(message)\u{1b}[0m\r\n")
    }
}

/// Thread-safe transport indirection and latest-viewport cache across reconnects.
/// Calls `TerminalTransport.updateViewport` and `send` while holding `lock` (must neither block nor re-enter).
private final class TransportRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var _transport: TerminalTransport?
    private var _latestViewport: (columns: Int, rows: Int)?
    private var _onFirstViewport: (@Sendable () -> Void)?
    private var _isReceivingPaused = false
    private var _isConnected = false
    private var _desiredThemeIsDark: Bool?
    private var _lastReportedThemeIsDark: Bool?
    private var _suppressesTerminalThemeReports = false
    /// What was typed before the tab first had its session. Nil from then on: over a lost connection a Return typed blind
    /// would run much later.
    private var heldInput: [Data]? = []

    var onFirstViewport: (@Sendable () -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onFirstViewport }
        set { lock.lock(); _onFirstViewport = newValue; lock.unlock() }
    }

    var hasViewport: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _latestViewport != nil
    }

    var columns: Int? {
        lock.lock()
        defer { lock.unlock() }
        return _latestViewport?.columns
    }

    var transport: TerminalTransport? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _transport
        }
        set {
            lock.lock()
            let changed = _transport.map(ObjectIdentifier.init) != newValue.map(ObjectIdentifier.init)
            _transport = newValue
            if changed {
                _isConnected = false
                _lastReportedThemeIsDark = nil
            }
            if let newValue, let viewport = _latestViewport {
                newValue.updateViewport(columns: viewport.columns, rows: viewport.rows)
            }
            if let newValue, _isReceivingPaused {
                newValue.setReceivingPaused(true)
            }
            lock.unlock()
        }
    }

    func isCurrent(_ transportID: ObjectIdentifier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCurrentLocked(transportID)
    }

    private func isCurrentLocked(_ transportID: ObjectIdentifier) -> Bool {
        _transport.map(ObjectIdentifier.init) == transportID
    }

    func send(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        if heldInput != nil {
            heldInput?.append(data)
        } else {
            var outbound = data
            if let reportedIsDark = ThemeReportMode.parseReport(data) {
                if _suppressesTerminalThemeReports {
                    return
                }
                let effectiveIsDark = _desiredThemeIsDark ?? reportedIsDark
                outbound = ThemeReportMode.report(isDark: effectiveIsDark)
                if _isConnected {
                    _lastReportedThemeIsDark = effectiveIsDark
                }
            }
            _transport?.send(outbound)
        }
    }

    func setDesiredTheme(isDark: Bool) {
        lock.lock()
        _desiredThemeIsDark = isDark
        lock.unlock()
    }

    func setSuppressingTerminalThemeReports(_ suppressed: Bool) {
        lock.lock()
        _suppressesTerminalThemeReports = suppressed
        lock.unlock()
    }

    func setConnected(_ connected: Bool, for transportID: ObjectIdentifier) {
        lock.lock()
        if isCurrentLocked(transportID) {
            _isConnected = connected
        }
        lock.unlock()
    }

    func resetThemeReportState(for transportID: ObjectIdentifier) {
        lock.lock()
        if isCurrentLocked(transportID) {
            _lastReportedThemeIsDark = nil
        }
        lock.unlock()
    }

    func sendDesiredThemeReport(for transportID: ObjectIdentifier) {
        lock.lock()
        defer { lock.unlock() }
        guard isCurrentLocked(transportID), _isConnected, let isDark = _desiredThemeIsDark else { return }
        _lastReportedThemeIsDark = isDark
        _transport?.send(ThemeReportMode.report(isDark: isDark))
    }

    func sendThemeReport(isDark: Bool, force: Bool) {
        lock.lock()
        defer { lock.unlock() }
        _desiredThemeIsDark = isDark
        guard _isConnected else { return }
        guard force || _lastReportedThemeIsDark != isDark else { return }
        _lastReportedThemeIsDark = isDark
        _transport?.send(ThemeReportMode.report(isDark: isDark))
    }

    /// The transport has its session, or was refused one and `sendsInput` is false.
    func endHoldingInput(sendsInput: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if sendsInput {
            heldInput?.forEach { _transport?.send($0) }
        }
        heldInput = nil
    }

    func setReceivingPaused(_ paused: Bool) {
        lock.lock()
        _isReceivingPaused = paused
        _transport?.setReceivingPaused(paused)
        lock.unlock()
    }

    func updateViewport(columns: Int, rows: Int) {
        lock.lock()
        let isFirst = _latestViewport == nil
        _latestViewport = (columns, rows)
        _transport?.updateViewport(columns: columns, rows: rows)
        let onFirstViewport = isFirst ? _onFirstViewport : nil
        lock.unlock()
        onFirstViewport?()
    }

    func resendLatestViewport() {
        lock.lock()
        if let viewport = _latestViewport {
            _transport?.updateViewport(columns: viewport.columns, rows: viewport.rows)
        }
        lock.unlock()
    }
}

/// The programs in a terminal that asked for the clipboard, until each has been sent its answer.
private final class ClipboardReads: @unchecked Sendable {
    private static let answer = Data("\u{1b}]52;".utf8)
    private let condition = NSCondition()
    private var waiting = 0
    private var hasAsked = false

    func noteAsked() {
        condition.withLock {
            waiting += 1
            hasAsked = true
        }
    }

    func noteSent(_ data: Data) {
        guard data.starts(with: Self.answer) else { return }
        condition.withLock {
            waiting = max(0, waiting - 1)
            condition.signal()
        }
    }

    /// False if none has asked since the last call.
    func waitUntilAnswered(until deadline: Date) -> Bool {
        condition.withLock {
            defer {
                waiting = 0
                hasAsked = false
            }
            while waiting > 0, condition.wait(until: deadline) {}
            return hasAsked
        }
    }
}

/// Coalesces transport-queue output chunks to at most one pending main-actor hop at a time.
private final class OutputSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var hopPending = false
    private var chunks = 0
    private var bytes = 0

    func noteChunk(byteCount: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        chunks += 1
        bytes += byteCount
        guard !hopPending else { return false }
        hopPending = true
        return true
    }

    func releaseHop() {
        lock.lock()
        hopPending = false
        lock.unlock()
    }

    func drain() -> (chunks: Int, bytes: Int) {
        lock.lock()
        defer { lock.unlock() }
        let drained = (chunks, bytes)
        chunks = 0
        bytes = 0
        hopPending = false
        return drained
    }
}

private final class UploadProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: UInt64 = 0
    private var isScheduled = false
    private let apply: @MainActor (UInt64) -> Void

    init(apply: @escaping @MainActor (UInt64) -> Void) {
        self.apply = apply
    }

    func note(_ sent: UInt64) {
        let schedule = lock.withLock {
            latest = max(latest, sent)
            guard !isScheduled else { return false }
            isScheduled = true
            return true
        }
        guard schedule else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            let value = self.lock.withLock {
                self.isScheduled = false
                return self.latest
            }
            self.apply(value)
        }
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isSet = false

    func set() {
        lock.lock()
        isSet = true
        lock.unlock()
    }

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let value = isSet
        isSet = false
        return value
    }
}

/// Disables the iOS idle timer while any active file/ZMODEM transfer runs (weakly tracks owners).
@MainActor
private enum TransferKeepAwake {
    #if os(iOS) && !targetEnvironment(macCatalyst)
        private final class Weak {
            weak var owner: AnyObject?
            init(_ owner: AnyObject) {
                self.owner = owner
            }
        }

        private static var active: [ObjectIdentifier: Weak] = [:]
    #endif

    static func update(_ owner: AnyObject, isTransferring: Bool) {
        #if os(iOS) && !targetEnvironment(macCatalyst)
            let id = ObjectIdentifier(owner)
            if isTransferring {
                active[id] = Weak(owner)
            } else {
                active.removeValue(forKey: id)
            }
            active = active.filter { $0.value.owner != nil }
            let keepAwake = !active.isEmpty
            guard UIApplication.shared.isIdleTimerDisabled != keepAwake else { return }
            UIApplication.shared.isIdleTimerDisabled = keepAwake
            AppLog.info(
                .transport,
                keepAwake
                    ? "a transfer is running; the screen stays on"
                    : "no transfer left; the screen may lock again"
            )
        #endif
    }
}
