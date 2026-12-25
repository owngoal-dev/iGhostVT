import Foundation
import XPC

/// Uploads a local file onto a daemon's device (`uploadFile`) over a dedicated pipelined link
/// with adaptive windowing, resume-on-link-loss, and best-effort remote cleanup on abort.
final class DaemonFileUpload: @unchecked Sendable {
    struct Failure: Error, LocalizedError {
        var message: String
        var errorDescription: String? {
            message
        }
    }

    private let endpoint: DaemonEndpoint
    private let file: URL
    private let name: String
    private let size: UInt64
    private let progress: @Sendable (UInt64) -> Void
    private let id = UInt64.random(in: 1 ... .max)
    private let queue = DispatchQueue(label: "\(AppEdition.identifierPrefix).upload", qos: .userInitiated)

    private static let maximumWindow = 8
    private static let replyTimeout: TimeInterval = 30
    private static let stallLimit: TimeInterval = 180

    // Only touched by the task running `run()`.
    private var link: DaemonLink?
    private var linkState: LinkState?
    private var window = maximumWindow

    init(
        endpoint: DaemonEndpoint,
        file: URL,
        name: String,
        size: UInt64,
        progress: @escaping @Sendable (UInt64) -> Void,
    ) {
        self.endpoint = endpoint
        self.file = file
        self.name = name
        self.size = size
        self.progress = progress
    }

    /// The path the file has on the host once all of it is there.
    func run() async throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let identity = Self.identity(of: handle)
        guard let identity, identity.size == size else {
            throw Failure(message: String(localized: "The file changed while it was being copied."))
        }
        var begun = false
        do {
            let path = try await begin()
            begun = true
            try await transfer(handle)
            // Read to the end, but an edit in place keeps the size: the
            // modification time says whether the bytes sent are the file's.
            guard Self.identity(of: handle) == identity else {
                throw Failure(message: String(localized: "The file changed while it was being copied."))
            }
            try Task.checkCancellation()
            drop()
            return path
        } catch {
            drop()
            if begun || error is CancellationError {
                abandon()
            }
            throw error
        }
    }

    // MARK: - Stages

    private func begin() async throws -> String {
        let lastProgress = Date()
        var attempt = 0
        while true {
            try Task.checkCancellation()
            guard let link = await liveLink() else {
                try await backOff(&attempt, since: lastProgress)
                continue
            }
            let message = XPCWire.message(.uploadFile)
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.upload, id)
            xpc_dictionary_set_string(message, iGhostVTWireKey.fileName, name)
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.fileSize, size)
            guard let reply = await send(message, over: link).reply() else {
                drop()
                try await backOff(&attempt, since: lastProgress)
                continue
            }
            let code = XPCWire.replyCode(of: reply)
            guard code == .success, let path = XPCWire.string(iGhostVTWireKey.path, in: reply) else {
                throw Failure(message: Self.reason(reply, code: code))
            }
            AppLog.info(.drop, "upload \(name): \(size) byte(s) to \(path)")
            return path
        }
    }

    private func transfer(_ handle: FileHandle) async throws {
        var held: UInt64 = 0
        var mustAsk = false
        var lastProgress = Date()
        var attempt = 0
        while held < size {
            try Task.checkCancellation()
            guard let link = await liveLink() else {
                try await backOff(&attempt, since: lastProgress)
                mustAsk = true
                continue
            }
            if mustAsk {
                let message = XPCWire.message(.uploadFile)
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.upload, id)
                guard let reply = await send(message, over: link).reply() else {
                    drop()
                    try await backOff(&attempt, since: lastProgress)
                    continue
                }
                let code = XPCWire.replyCode(of: reply)
                guard code == .success else {
                    throw Failure(message: Self.reason(reply, code: code))
                }
                held = xpc_dictionary_get_uint64(reply, iGhostVTWireKey.offset)
                mustAsk = false
                AppLog.info(.drop, "upload \(name): resuming at \(held) of \(size), \(window) part(s) in flight")
                progress(held)
                if held >= size {
                    break
                }
            }
            let before = held
            let outcome = try await pump(from: held, handle: handle, over: link)
            held = outcome.held
            if held > before {
                lastProgress = Date()
                attempt = 0
                progress(held)
            }
            switch outcome.end {
            case .done:
                break
            case .linkFailed:
                AppLog.info(.drop, "upload \(name): link failed at \(held) of \(size)")
                drop()
                mustAsk = true
                if held < size {
                    try await backOff(&attempt, since: lastProgress)
                }
            case .misaligned:
                AppLog.info(.drop, "upload \(name): the host holds other than \(held), asking")
                mustAsk = true
                try await backOff(&attempt, since: lastProgress)
            case let .refused(message):
                AppLog.warning(.drop, "upload \(name): refused at \(held): \(message)")
                throw Failure(message: message)
            }
        }
    }

    // MARK: - Parts

    private enum PumpEnd {
        case done
        /// No answer, or the link went: the host may hold more than `held`.
        case linkFailed
        /// The host holds something other than what was sent against.
        case misaligned
        case refused(String)
    }

    private enum PartResult: Sendable {
        case accepted(UInt64)
        case misaligned
        case linkFailed
        case refused(String)
    }

    /// Sends chunks in file order on the caller's task (child tasks only await replies).
    private func pump(
        from start: UInt64,
        handle: FileHandle,
        over link: DaemonLink,
    ) async throws -> (held: UInt64, end: PumpEnd) {
        try handle.seek(toOffset: start)
        // Snapshot once so child tasks never observe a replaced `linkState`.
        guard let state = linkState else { return (start, .linkFailed) }
        let id = id
        var next = start
        var held = start
        var end = PumpEnd.done
        var acceptedSinceGrowth = 0
        // Closing the link on cancel resolves in-flight replies immediately.
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: PartResult.self) { group in
                var inFlight = 0
                func sendNext() throws {
                    try Task.checkCancellation()
                    let count = Int(min(UInt64(iGhostVTProtocol.uploadChunkByteCount), size - next))
                    guard count > 0, let data = try? handle.read(upToCount: count), data.count == count else {
                        state.markLost()
                        link.cancel()
                        throw Failure(message: String(localized: "The file changed while it was being copied."))
                    }
                    let message = XPCWire.message(.uploadFile)
                    xpc_dictionary_set_uint64(message, iGhostVTWireKey.upload, id)
                    xpc_dictionary_set_uint64(message, iGhostVTWireKey.offset, next)
                    XPCWire.setData(data, iGhostVTWireKey.data, in: message)
                    next += UInt64(count)
                    let pending = send(message, over: link)
                    group.addTask {
                        guard let reply = await pending.reply() else { return .linkFailed }
                        let code = XPCWire.replyCode(of: reply)
                        switch code {
                        case .success:
                            return .accepted(xpc_dictionary_get_uint64(reply, iGhostVTWireKey.offset))
                        case .invalidRequest where xpc_dictionary_get_value(reply, iGhostVTWireKey.offset) != nil:
                            return .misaligned
                        default:
                            return .refused(Self.reason(reply, code: code))
                        }
                    }
                    inFlight += 1
                }
                while inFlight < window, next < size {
                    try sendNext()
                }
                while let result = try await group.next() {
                    inFlight -= 1
                    switch result {
                    case let .accepted(offset):
                        held = max(held, offset)
                        if held > next {
                            next = held
                            try handle.seek(toOffset: next)
                        }
                        acceptedSinceGrowth += 1
                        if window < Self.maximumWindow, acceptedSinceGrowth >= window {
                            window += 1
                            acceptedSinceGrowth = 0
                        }
                        while inFlight < window, next < size {
                            try sendNext()
                        }
                        progress(held)
                        continue
                    case .misaligned:
                        end = .misaligned
                    case .linkFailed:
                        end = .linkFailed
                        if state.didTimeOut {
                            window = max(1, window / 2)
                        }
                    case let .refused(message):
                        end = .refused(message)
                    }
                    state.markLost()
                    link.cancel()
                    group.cancelAll()
                    return
                }
            }
        } onCancel: {
            state.markLost()
            link.cancel()
        }
        try Task.checkCancellation()
        return (held, end)
    }

    // MARK: - The link

    private func liveLink() async -> DaemonLink? {
        if let link, linkState?.isLost == false {
            return link
        }
        drop()
        guard let fresh = endpoint.makeLink(queue: queue) else { return nil }
        let state = LinkState()
        fresh.activate { event in
            if case .lost = event {
                state.markLost()
            }
        }
        link = fresh
        linkState = state
        guard let reply = await send(XPCWire.message(.hello), over: fresh).reply(),
              XPCWire.replyCode(of: reply) == .success
        else {
            drop()
            return nil
        }
        return fresh
    }

    private func drop() {
        link?.cancel()
        link = nil
        linkState = nil
    }

    /// Best-effort remote cleanup over a fresh link (the host also expires uploads after 15 min).
    private func abandon() {
        let id = id
        endpoint.request(
            .uploadFile,
            queueLabel: "\(AppEdition.identifierPrefix).upload.abandon",
            timeout: Self.replyTimeout,
            configure: { message in
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.upload, id)
                xpc_dictionary_set_bool(message, iGhostVTWireKey.cancel, true)
            },
            decode: { _ in () },
            completion: { _ in },
        )
    }

    private func send(_ message: xpc_object_t, over link: DaemonLink) -> PendingReply {
        let pending = PendingReply()
        let state = linkState
        let sentAt = Date()
        watch(pending, state: state, from: sentAt, after: Self.replyTimeout)
        link.send(message) { reply in
            let valid = XPCWire.validReplyCode(of: reply) != nil
            if valid {
                state?.noteAnswer()
            } else {
                state?.markLost()
            }
            pending.resolve(valid ? XPCBox(reply) : nil)
        }
        return pending
    }

    /// Times out only after the link has returned no replies at all for `replyTimeout`.
    private func watch(_ pending: PendingReply, state: LinkState?, from sentAt: Date, after delay: TimeInterval) {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard !pending.isResolved else { return }
            // Use `<`, not `max`/`>=`, to avoid back-deployed Date comparison on iOS 15/27.2 SDK.
            let lastAnswer = state?.lastAnswer ?? sentAt
            let quiet = Date().timeIntervalSince(sentAt < lastAnswer ? lastAnswer : sentAt)
            if quiet >= Self.replyTimeout || self == nil {
                if pending.resolve(nil) {
                    state?.markTimedOut()
                }
            } else {
                self?.watch(pending, state: state, from: sentAt, after: Self.replyTimeout - quiet)
            }
        }
    }

    private func backOff(_ attempt: inout Int, since lastProgress: Date) async throws {
        guard Date().timeIntervalSince(lastProgress) < Self.stallLimit else {
            throw Failure(message: String(localized: "The other device stopped answering."))
        }
        let delay = min(8.0, 0.5 * pow(2, Double(attempt)))
        attempt += 1
        AppLog.info(.drop, "upload \(name): link down, trying again in \(delay)s")
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }

    // MARK: - Wire

    private static func reason(_ reply: xpc_object_t, code: iGhostVTReplyCode) -> String {
        if let message = XPCWire.string(iGhostVTWireKey.errorMessage, in: reply) {
            return message
        }
        switch code {
        case .unknownSession:
            return String(localized: "The other device gave up on the file.")
        default:
            return String(localized: "The other device could not take the file.")
        }
    }

    private struct FileIdentity: Equatable {
        var size: UInt64
        var modified: timespec

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.size == rhs.size && lhs.modified.tv_sec == rhs.modified.tv_sec
                && lhs.modified.tv_nsec == rhs.modified.tv_nsec
        }
    }

    private static func identity(of handle: FileHandle) -> FileIdentity? {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return nil }
        return FileIdentity(size: UInt64(info.st_size), modified: info.st_mtimespec)
    }
}

/// What one link has done: whether it is gone, whether it went quiet, and
/// when it last answered anything.
private final class LinkState: @unchecked Sendable {
    private let lock = NSLock()
    private var lost = false
    private var timedOut = false
    private var answeredAt: Date?

    var isLost: Bool {
        lock.withLock { lost }
    }

    var didTimeOut: Bool {
        lock.withLock { timedOut }
    }

    var lastAnswer: Date? {
        lock.withLock { answeredAt }
    }

    func markLost() {
        lock.withLock { lost = true }
    }

    func markTimedOut() {
        lock.withLock {
            lost = true
            timedOut = true
        }
    }

    func noteAnswer() {
        lock.withLock { answeredAt = Date() }
    }
}

private final class PendingReply: @unchecked Sendable {
    private let lock = NSLock()
    private var resolved = false
    private var value: XPCBox?
    private var waiter: CheckedContinuation<XPCBox?, Never>?

    var isResolved: Bool {
        lock.withLock { resolved }
    }

    @discardableResult
    func resolve(_ value: XPCBox?) -> Bool {
        let (won, waiter): (Bool, CheckedContinuation<XPCBox?, Never>?) = lock.withLock {
            guard !resolved else { return (false, nil) }
            resolved = true
            self.value = value
            let waiter = self.waiter
            self.waiter = nil
            return (true, waiter)
        }
        waiter?.resume(returning: value)
        return won
    }

    func reply() async -> xpc_object_t? {
        let box: XPCBox? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let ready: Bool = lock.withLock {
                    if resolved {
                        return true
                    }
                    waiter = continuation
                    return false
                }
                if ready {
                    continuation.resume(returning: lock.withLock { value })
                }
            }
        } onCancel: {
            resolve(nil)
        }
        return box?.object
    }
}
