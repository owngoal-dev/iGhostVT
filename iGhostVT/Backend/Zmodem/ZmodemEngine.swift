//
//  ZmodemEngine.swift
//  iGhostVT
//

import Foundation

enum ZmodemDirection {
    case download
    case upload
}

enum ZmodemTransferPhase: Equatable {
    case active
    case done
    case cancelled
    /// A drop's copy to another device that did not get there; what went
    /// wrong is the caption.
    case failed(String)
}

struct ZmodemTransferInfo: Equatable {
    var direction: ZmodemDirection
    var name: String
    var transferred: UInt64
    var total: UInt64?
    var phase: ZmodemTransferPhase = .active
    /// A drop's copy is held until the tab's own connection is up: the
    /// paste that follows it travels on that connection.
    var isWaitingForConnection = false
}

/// Every mutable field is touched only on `queue`; the public entry points hop
/// onto it. That invariant is what `@unchecked Sendable` asserts.
final class ZmodemEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "wiki.qaq.ighostvt.zmodem")

    private let sink: @Sendable ([UInt8]) -> Void
    private let passthrough: @Sendable ([UInt8]) -> Void
    private let makeWriter: @Sendable () -> ZmodemFileWriter
    private let requestSource: @Sendable (@escaping @Sendable (ZmodemFileSource?) -> Void) -> Void
    private let onState: @Sendable (ZmodemTransferInfo?) -> Void

    /// `suspended`: a download whose link dropped, kept for the next link
    /// to the same session (`suspendForLostLink`, `resume`).
    /// `draining`: a download cancelled here, whose sender is still being
    /// heard out (`drain`).
    private enum Mode { case idle, awaitingSource, active, draining, discarding, suspended }
    private var mode: Mode = .idle
    private var direction: ZmodemDirection = .download
    private var detector = ZmodemDetector()
    private var parser: ZmodemParser?
    private var receiver: ZmodemReceiver?
    private var sender: ZmodemSender?
    private var info: ZmodemTransferInfo?

    private var watchdog: DispatchSourceTimer?
    private static let stallTimeout = 30
    private static let quietSenderTimeout = 10
    // Invalidates a scheduled confirmation-fade when a new transfer starts.
    private var dismissGeneration: UInt64 = 0
    private static let confirmationLinger = 3.0

    init(
        sink: @escaping @Sendable ([UInt8]) -> Void,
        passthrough: @escaping @Sendable ([UInt8]) -> Void,
        makeWriter: @escaping @Sendable () -> ZmodemFileWriter,
        requestSource: @escaping @Sendable (@escaping @Sendable (ZmodemFileSource?) -> Void) -> Void,
        onState: @escaping @Sendable (ZmodemTransferInfo?) -> Void,
    ) {
        self.sink = sink
        self.passthrough = passthrough
        self.makeWriter = makeWriter
        self.requestSource = requestSource
        self.onState = onState
    }

    // MARK: Inputs (any thread)

    func ingest(_ data: Data) {
        let bytes = [UInt8](data)
        queue.async { [weak self] in self?.process(bytes) }
    }

    func cancel() {
        queue.async { [weak self] in self?.abort() }
    }

    func reset() {
        queue.async { [weak self] in self?.teardown(notify: true) }
    }

    private func abandonLocked() -> Bool {
        let wasRunning = mode != .idle && mode != .draining && mode != .discarding
        if wasRunning {
            AppLog.warning(.zmodem, "link lost mid-transfer direction=\(direction)")
        }
        teardown(notify: false)
        return wasRunning
    }

    enum LinkLoss {
        case idle
        case suspended
        case abandoned
    }

    /// Keeps an active download suspended for resume on the next link to the same session; abandons uploads.
    func suspendForLostLink() -> LinkLoss {
        queue.sync {
            guard mode == .active || mode == .suspended, direction == .download, receiver != nil else {
                return abandonLocked() ? .abandoned : .idle
            }
            if mode == .active {
                AppLog.warning(.zmodem, "link lost mid-download; keeping it for the next link")
            }
            mode = .suspended
            parser = nil
            cancelWatchdog()
            cancelNudge()
            return .suspended
        }
    }

    /// Resumes a suspended download with a fresh parser and periodic ZRPOS nudges until the sender resyncs.
    func resume() {
        queue.async { [weak self] in
            guard let self, mode == .suspended, let receiver else { return }
            AppLog.info(.zmodem, "resuming the download on the new link")
            let parser = ZmodemParser()
            parser.onEvent = { [weak self] event in self?.dispatch(event) }
            self.parser = parser
            mode = .active
            armWatchdog()
            receiver.resume()
            scheduleNudge()
        }
    }

    func abandonSuspended() {
        queue.async { [weak self] in
            guard let self, mode == .suspended else { return }
            AppLog.warning(.zmodem, "the session of a suspended download did not come back")
            receiver?.abandon()
        }
    }

    private var nudge: DispatchSourceTimer?
    private static let nudgeInterval = 3

    private func scheduleNudge() {
        cancelNudge()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(Self.nudgeInterval), repeating: .seconds(Self.nudgeInterval))
        timer.setEventHandler { [weak self] in
            guard let self, mode == .active, let receiver, receiver.isResynchronizing else {
                self?.cancelNudge()
                return
            }
            receiver.resume()
        }
        nudge = timer
        timer.resume()
    }

    private func cancelNudge() {
        nudge?.cancel()
        nudge = nil
    }

    /// Swallows leftover ZMODEM framing after reconnect and cancels only once ZDLE bytes appear (avoids sending CAN to a live shell).
    func discardInterruptedTransfer() {
        queue.async { [weak self] in
            guard let self else { return }
            mode = .discarding
            discardTail = []
            hasCancelledInterrupted = false
            let generation = dismissGeneration
            queue.asyncAfter(deadline: .now() + Self.discardLimit) { [weak self] in
                guard let self, mode == .discarding, dismissGeneration == generation else { return }
                AppLog.warning(.zmodem, "interrupted transfer: no end seen in \(Int(Self.discardLimit)) s, showing output again")
                mode = .idle
            }
        }
    }

    func discardForeignTransfer() {
        queue.async { [weak self] in
            guard let self, mode == .idle else { return }
            AppLog.info(.zmodem, "attached mid-transfer: swallowing the sender's stream")
            discardInterruptedTransfer()
        }
    }

    private var discardTail: [UInt8] = []
    private var hasCancelledInterrupted = false
    private static let discardLimit: TimeInterval = 15

    private func discard(_ bytes: [UInt8]) {
        // ZDLE is in every ZMODEM header and, escaped, all through its data;
        // terminal text has no use for it.
        let looksLikeText = !bytes.contains(0x18)
        if !hasCancelledInterrupted {
            if looksLikeText {
                AppLog.info(.zmodem, "interrupted transfer: the other end already stopped")
                mode = .idle
                process(bytes)
                return
            }
            hasCancelledInterrupted = true
            AppLog.info(.zmodem, "interrupted transfer still running on the other end: cancelling it")
            emit(ZmodemEncoder.cancelSequence())
        }
        let window = discardTail + bytes
        if let end = ZmodemStreamScanner.endIndex(in: window) {
            AppLog.info(.zmodem, "interrupted transfer ended on the other end")
            mode = .idle
            discardTail = []
            let rest = Array(window[end...])
            if !rest.isEmpty {
                process(rest)
            }
            return
        }
        discardTail = Array(window.suffix(64))
    }

    // MARK: Engine queue

    private static func hex(_ bytes: [UInt8]) -> String {
        bytes.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    private func process(_ bytes: [UInt8]) {
        switch mode {
        case .idle:
            let bytes = skippingFarewell(bytes)
            let result = detector.feed(bytes)
            if !result.passthrough.isEmpty {
                passthrough(result.passthrough)
            }
            if let trigger = result.trigger {
                AppLog.info(.zmodem, "trigger \(trigger) in=\(bytes.count)B parserBytes=\(result.parserBytes.count)B")
                start(trigger, initial: result.parserBytes)
            }
        case .awaitingSource, .active:
            AppLog.verbose(.zmodem, "ingest \(bytes.count)B mode=\(mode) [\(Self.hex(bytes))]")
            drawRest(parser?.feed(bytes) ?? [])
        case .draining:
            drain(bytes)
        case .discarding:
            discard(bytes)
        case .suspended:
            // Live output before the next link said which session it
            // reached; `resume` or `abandonSuspended` follows at once.
            break
        }
    }

    /// Draws what follows the frame that ended a conversation: a shell's
    /// prompt often shares its chunk.
    private func drawRest(_ rest: ArraySlice<UInt8>) {
        if mode == .idle, !rest.isEmpty {
            process(Array(rest))
        }
    }

    /// What the other end may still write, in this order, once `event` has
    /// ended the conversation. Nil when it has not.
    private static func farewell(after event: ZParserEvent) -> [[UInt8]]? {
        switch event {
        case .abort:
            // The rest of its CAN run and backspaces, then the empty block
            // a stock `sz` closes a cancelled file with and flushes as it exits.
            [[UInt8]](repeating: [Zmodem.ZDLE], count: 10) + [[UInt8]](repeating: [0x08], count: 10)
                + [[Zmodem.ZDLE, Zmodem.ZCRCE, 0xE7, 0x06, 0x6B, Zmodem.ZDLE, 0xD1]]
        case let .header(header) where header.type == .fin:
            // The header's line end, then "OO" once it has heard our ZFIN.
            [[0x0D], [0x0A], [0x8A], [Zmodem.XON], Array("OO".utf8)]
        default:
            nil
        }
    }

    private var farewell: ArraySlice<[UInt8]> = []

    private func skippingFarewell(_ bytes: [UInt8]) -> [UInt8] {
        var rest = bytes[...]
        while let next = farewell.firstIndex(where: { rest.starts(with: $0) }) {
            rest = rest.dropFirst(farewell[next].count)
            farewell = farewell[(next + 1)...]
        }
        if !rest.isEmpty {
            farewell = []
        }
        return Array(rest)
    }

    // MARK: After a cancel

    private var isSenderQuiet = false
    private static let quietAfterCancel = 1

    /// The sender reads a cancel only after all it already wrote, file data
    /// that would be drawn as garbage. It may then leave without a CAN run,
    /// and a link can stall for longer than any pause worth waiting out, so
    /// neither alone says it is gone: a second without a ZDLE shows what the
    /// shell may have printed, and blocks that come later are still
    /// swallowed until `discardLimit` passes without one.
    private func beginDrain(_ parser: ZmodemParser) {
        self.parser = parser
        mode = .draining
        isSenderQuiet = false
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(Self.quietAfterCancel))
        timer.setEventHandler { [weak self] in self?.drainTimedOut() }
        watchdog = timer
        timer.resume()
    }

    private func drain(_ bytes: [UInt8]) {
        // The next `sz` or `rz` of a script. File data never holds a hex
        // header: its ZDLE would be escaped.
        let result = detector.feed(bytes)
        if let trigger = result.trigger {
            endDrain()
            start(trigger, initial: result.parserBytes)
            return
        }
        if bytes.contains(Zmodem.ZDLE) {
            isSenderQuiet = false
            watchdog?.schedule(deadline: .now() + .seconds(Self.quietAfterCancel))
        } else if isSenderQuiet {
            passthrough(bytes)
            return
        }
        drawRest(parser?.feed(bytes) ?? [])
    }

    private func drainTimedOut() {
        guard mode == .draining else { return }
        guard !isSenderQuiet else {
            endDrain()
            return
        }
        isSenderQuiet = true
        watchdog?.schedule(deadline: .now() + Self.discardLimit)
        if let held = parser?.unframed, !held.isEmpty, Self.readsAsText(held) {
            passthrough(held)
        }
    }

    /// Not `teardown`, which would keep the cancelled transfer's pill from
    /// fading.
    private func endDrain() {
        cancelWatchdog()
        parser?.stop()
        parser = nil
        detector = ZmodemDetector()
        mode = .idle
    }

    /// Whether terminal output could hold these bytes; a block of file data
    /// the link cut short has control bytes it never uses.
    private static func readsAsText(_ bytes: [UInt8]) -> Bool {
        bytes.allSatisfy { $0 >= 0x20 || (0x07 ... 0x0F).contains($0) || $0 == 0x1B }
    }

    private func start(_ trigger: ZmodemDetector.Trigger, initial: [UInt8]) {
        dismissGeneration &+= 1
        let parser = ZmodemParser()
        parser.onEvent = { [weak self] event in self?.dispatch(event) }
        self.parser = parser
        armWatchdog()

        switch trigger {
        case .download:
            direction = .download
            let writer = makeWriter()
            let receiver = ZmodemReceiver(send: { [weak self] in self?.emit($0) }, writer: writer)
            receiver.onProgress = { [weak self] name, got, total in
                self?.report(name: name, transferred: got, total: total)
            }
            receiver.onFinished = { [weak self] ok in self?.finished(ok) }
            self.receiver = receiver
            mode = .active
            report(name: "", transferred: 0, total: nil)
            receiver.begin()
            drawRest(parser.feed(initial))

        case .upload:
            direction = .upload
            mode = .awaitingSource
            report(name: "", transferred: 0, total: nil)
            parser.feed(initial)
            requestSource { [weak self] source in
                self?.deliverSource(source)
            }
        }
    }

    private func deliverSource(_ source: ZmodemFileSource?) {
        queue.async { [weak self] in self?.attachSource(source) }
    }

    private func attachSource(_ source: ZmodemFileSource?) {
        AppLog.info(.zmodem, "attachSource mode=\(mode) source=\(source != nil)")
        guard mode == .awaitingSource else {
            source?.finish(completed: false)
            return
        }
        guard let source else {
            abort()
            return
        }
        let sender = ZmodemSender(send: { [weak self] in self?.emit($0) }, source: source)
        sender.onProgress = { [weak self] name, got, total in
            self?.report(name: name, transferred: got, total: total)
        }
        sender.onFinished = { [weak self] ok in self?.finished(ok) }
        self.sender = sender
        mode = .active
        sender.begin()
    }

    private func dispatch(_ event: ZParserEvent) {
        let farewell = Self.farewell(after: event)
        if mode == .draining {
            if let farewell {
                endDrain()
                self.farewell = farewell[...]
            }
            return
        }
        petWatchdog()
        switch event {
        case let .header(header): AppLog.info(.zmodem, "<- header \(header.type) pos=\(header.position)")
        case let .data(bytes, end): AppLog.verbose(.zmodem, "<- data \(bytes.count)B end=\(end)")
        case .badCRC: AppLog.warning(.zmodem, "<- BADCRC")
        case .abort: AppLog.warning(.zmodem, "<- ABORT")
        case .noise: break
        }
        switch direction {
        case .download:
            receiver?.handle(event)
            // The sender answers a ZEOF's ZRINIT at once if it is still
            // there; one that went quiet is not worth the full stall.
            if receiver?.isAwaitingSenderAfterCompleteFiles == true {
                watchdog?.schedule(deadline: .now() + .seconds(Self.quietSenderTimeout))
            }
        case .upload: sender?.handle(event)
        }
        if let farewell, mode == .idle {
            self.farewell = farewell[...]
        }
    }

    private func emit(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        AppLog.verbose(.zmodem, "-> \(bytes.count)B [\(Self.hex(bytes))]")
        sink(bytes)
    }

    private var lastStateEmit = DispatchTime.now()
    private static let progressThrottleNanos: UInt64 = 100_000_000

    private func report(name: String, transferred: UInt64, total: UInt64?) {
        let info = ZmodemTransferInfo(direction: direction, name: name, transferred: transferred, total: total)
        self.info = info
        // Throttle progress to ~10 Hz with a trailing emit so bursty slow links don't stall on stale progress.
        let now = DispatchTime.now()
        let elapsed = now.uptimeNanoseconds > lastStateEmit.uptimeNanoseconds
            ? now.uptimeNanoseconds - lastStateEmit.uptimeNanoseconds : 0
        guard transferred == 0 || elapsed >= Self.progressThrottleNanos else {
            guard !isTrailingEmitScheduled else { return }
            isTrailingEmitScheduled = true
            let generation = dismissGeneration
            queue.asyncAfter(deadline: lastStateEmit + .nanoseconds(Int(Self.progressThrottleNanos))) { [weak self] in
                guard let self else { return }
                isTrailingEmitScheduled = false
                guard generation == dismissGeneration, mode == .active, let info = self.info else { return }
                lastStateEmit = DispatchTime.now()
                onState(info)
            }
            return
        }
        lastStateEmit = now
        onState(info)
    }

    private var isTrailingEmitScheduled = false

    private func finished(_ ok: Bool) {
        AppLog.info(.zmodem, "finished ok=\(ok) direction=\(direction)")
        // A successful download confirms "Saved …" after the save picker (posted
        // by the file bridge), so suppress the pill's own confirmation here.
        if ok, direction == .download {
            teardown(notify: true)
            return
        }
        let confirmation = info.map {
            ZmodemTransferInfo(
                direction: $0.direction,
                name: $0.name,
                transferred: $0.transferred,
                total: $0.total,
                phase: ok ? .done : .cancelled,
            )
        }
        teardown(notify: false)
        guard let confirmation else {
            self.onState(nil)
            return
        }
        info = confirmation
        onState(confirmation)
        dismissGeneration &+= 1
        let generation = dismissGeneration
        queue.asyncAfter(deadline: .now() + Self.confirmationLinger) { [weak self] in
            guard let self, self.dismissGeneration == generation else { return }
            self.info = nil
            onState(nil)
        }
    }

    private func abort() {
        guard mode != .idle, mode != .draining else { return }
        AppLog.warning(.zmodem, "abort mode=\(mode) direction=\(direction)")
        switch direction {
        case .download:
            if let receiver {
                let sending = mode == .active ? parser : nil
                parser = nil // `teardown` stops it, and `drain` needs it
                receiver.cancel() // tears down via onFinished
                if let sending {
                    beginDrain(sending)
                }
                return
            }
        case .upload:
            if sender != nil {
                sender?.cancel(); return
            }
        }
        emit(ZmodemEncoder.cancelSequence())
        teardown(notify: true)
    }

    private func teardown(notify: Bool) {
        cancelWatchdog()
        cancelNudge()
        dismissGeneration &+= 1
        mode = .idle
        farewell = []
        parser?.stop()
        parser = nil
        receiver = nil
        sender = nil
        detector = ZmodemDetector()
        if notify, info != nil {
            info = nil
            onState(nil)
        }
    }

    // MARK: Watchdog

    private func armWatchdog() {
        cancelWatchdog()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(Self.stallTimeout))
        timer.setEventHandler { [weak self] in self?.stalled() }
        watchdog = timer
        timer.resume()
    }

    private func stalled() {
        if direction == .download, let receiver, receiver.senderWentQuiet() {
            AppLog.info(.zmodem, "sender went quiet after its last file arrived whole; done")
            return
        }
        abort()
    }

    private func petWatchdog() {
        watchdog?.schedule(deadline: .now() + .seconds(Self.stallTimeout))
    }

    private func cancelWatchdog() {
        watchdog?.cancel()
        watchdog = nil
    }
}

/// Locates and strips ZMODEM conversations from raw terminal output (replays and interrupted streams).
/// Conversations start at `**` ZDLE `B` and end at ZFIN (+ optional `OO`) or a 5+ CAN run; ZDLE inside data is always escaped.
enum ZmodemStreamScanner {
    private static let start: [UInt8] = [0x2A, 0x2A, 0x18, 0x42]
    private static let finish: [UInt8] = [0x2A, 0x2A, 0x18, 0x42, 0x30, 0x38]
    private static let cancelRun = 5

    static func startIndex(in bytes: [UInt8], from: Int = 0) -> Int? {
        index(of: start, in: bytes, from: from)
    }

    static func endIndex(in bytes: [UInt8], from: Int = 0) -> Int? {
        var cursor = from
        while cursor < bytes.count {
            let next = bytes[cursor]
            if next == 0x18 {
                var run = cursor
                while run < bytes.count, bytes[run] == 0x18 {
                    run += 1
                }
                if run - cursor >= cancelRun {
                    while run < bytes.count, bytes[run] == 0x08 {
                        run += 1
                    }
                    return run
                }
                cursor = run
                continue
            }
            if next == 0x2A, bytes[cursor...].starts(with: finish) {
                var end = cursor + finish.count
                while end < bytes.count, bytes[end] != 0x0D {
                    end += 1
                }
                guard end < bytes.count else { return nil }
                end += 1
                while end < bytes.count, [0x0A, 0x8A, 0x11].contains(bytes[end]) {
                    end += 1
                }
                if end + 1 < bytes.count, bytes[end] == 0x4F, bytes[end + 1] == 0x4F {
                    end += 2
                }
                return end
            }
            cursor += 1
        }
        return nil
    }

    static func strip(_ replay: [UInt8]) -> (bytes: [UInt8], removed: Bool) {
        var kept: [UInt8] = []
        kept.reserveCapacity(replay.count)
        var cursor = 0
        var removed = false
        while let header = startIndex(in: replay, from: cursor) {
            // sz announces itself as "rz\r" before its first header.
            var begin = header
            if header - cursor >= 3, replay[(header - 3) ..< header].elementsEqual("rz\r".utf8) {
                begin = header - 3
            }
            kept.append(contentsOf: replay[cursor ..< begin])
            removed = true
            guard let end = endIndex(in: replay, from: header + start.count) else {
                return (kept, true)
            }
            cursor = end
        }
        kept.append(contentsOf: replay[cursor...])
        return (kept, removed)
    }

    static func index(of needle: [UInt8], in haystack: [UInt8], from: Int = 0) -> Int? {
        guard haystack.count >= needle.count, from <= haystack.count - needle.count else { return nil }
        for position in from ... (haystack.count - needle.count) where haystack[position...].starts(with: needle) {
            return position
        }
        return nil
    }
}
