//
//  ShortcutDaemonClient.swift
//  iGhostVT
//

import Dispatch
import Foundation
@preconcurrency import XPC

/// Errors surfaced to Shortcuts when a terminal intent fails.
enum ShortcutError: Error {
    case daemonUnreachable
    case timedOut
    case unknownSession
    case sessionBusy
    case sessionLimitReached
    /// The session's program is not reading its terminal and the daemon is
    /// already holding all the input it will hold for it.
    case inputBacklog
    case spawnFailed
    case refused(String)
    case sessionLingered
    case commandTimedOut
    case noWindow
}

@available(iOS 16.0, macCatalyst 16.0, *)
extension ShortcutError: CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .daemonUnreachable:
            "The terminal helper is not running. Open iGhostVT and try again."
        case .timedOut:
            "The terminal helper did not respond in time. Try again."
        case .unknownSession:
            "That terminal session no longer exists."
        case .sessionBusy:
            "That terminal session is already open in another window."
        case .sessionLimitReached:
            "The session limit has been reached. Close a session and try again."
        case .inputBacklog:
            "The session's program is not reading its input. Wait for it to catch up and try again."
        case .spawnFailed:
            "The shell could not be started. Check the default shell in iGhostVT Settings."
        case let .refused(detail):
            "\(detail)"
        case .sessionLingered:
            "The terminal session did not end in time. Try again."
        case .commandTimedOut:
            "The command did not finish in time. Increase the time limit and try again."
        case .noWindow:
            "iGhostVT could not open a window. Try again."
        }
    }
}

/// One daemon session as an intent sees it — a `listSessions` row.
struct ShortcutSession: Sendable, Equatable {
    var id: UInt64
    var title: String
    var columns: UInt16
    var rows: UInt16
    var isAttached: Bool
    var processName: String?
    var foregroundIsShell: Bool?
    var currentDirectory: String?
}

/// The replay a `snapshotSession` reply carries, with the grid it was
/// written on.
struct ShortcutSnapshot: Sendable {
    var columns: UInt16
    var rows: UInt16
    var replay: Data

    /// The grid the replay is rendered on: the session's, or the nominal
    /// one when the daemon reported none.
    var gridColumns: UInt16 {
        columns == 0 ? iGhostVTProtocol.defaultColumns : columns
    }

    var gridRows: UInt16 {
        rows == 0 ? iGhostVTProtocol.defaultRows : rows
    }

    /// The replay rendered the way `ighostvt-cli capture` renders it.
    func text(fullTranscript: Bool) -> String {
        fullTranscript ? transcript().text : render().screenText()
    }

    /// The transcript with the shell's prompt marks, for cutting one
    /// command's output out of it.
    func transcript() -> ScreenRenderer.Transcript {
        render().transcript()
    }

    private func render() -> ScreenRenderer {
        let renderer = ScreenRenderer(columns: gridColumns, rows: gridRows)
        renderer.feed(replay)
        return renderer
    }
}

/// One-per-intent async client to `ighostvtd` (`list`, `open`, `snapshot`, `inject`, `close`, `detach`).
/// Uses non-attaching operations so open tabs are not displaced; newly opened sessions must call `detachSession` before a tab attaches.
final class ShortcutDaemonClient: @unchecked Sendable {
    private static let requestTimeout: TimeInterval = 6

    private let queue = DispatchQueue(label: "wiki.qaq.ighostvt.shortcuts.xpc", qos: .userInitiated)
    private let lock = NSLock()
    private var link: XPCDaemonLink?

    static func withConnection<T: Sendable>(
        _ body: @Sendable (ShortcutDaemonClient) async throws -> T,
    ) async throws -> T {
        let client = ShortcutDaemonClient()
        // Cancel even if `connect()` throws after activating the link.
        defer { client.cancel() }
        try await client.connect()
        return try await body(client)
    }

    func connect() async throws {
        guard let link = XPCDaemonLink(queue: queue) else {
            throw ShortcutError.daemonUnreachable
        }
        link.activate { _ in }
        lock.withLock { self.link = link }
        do {
            try await request(.hello) { _ in }
        } catch ShortcutError.refused, ShortcutError.timedOut {
            throw ShortcutError.daemonUnreachable
        }
    }

    func cancel() {
        let link = lock.withLock { () -> XPCDaemonLink? in
            defer { self.link = nil }
            return self.link
        }
        link?.cancel()
    }

    // MARK: - Operations

    func listSessions() async throws -> [ShortcutSession] {
        try await request(.listSessions, decode: Self.sessions(in:))
    }

    func session(_ id: UInt64) async throws -> ShortcutSession {
        guard let session = try await listSessions().first(where: { $0.id == id }) else {
            throw ShortcutError.unknownSession
        }
        return session
    }

    func snapshot(_ id: UInt64) async throws -> ShortcutSnapshot {
        try await request(
            .snapshotSession,
            fill: {
                xpc_dictionary_set_uint64($0, iGhostVTWireKey.sessionID, id)
            },
            decode: { reply in
                ShortcutSnapshot(
                    columns: UInt16(truncatingIfNeeded: xpc_dictionary_get_uint64(reply, iGhostVTWireKey.columns)),
                    rows: UInt16(truncatingIfNeeded: xpc_dictionary_get_uint64(reply, iGhostVTWireKey.rows)),
                    replay: XPCWire.data(iGhostVTWireKey.data, in: reply) ?? Data(),
                )
            }
        )
    }

    func inject(_ bytes: [UInt8], into id: UInt64) async throws {
        guard !bytes.isEmpty else { return }
        var offset = 0
        repeat {
            let end = min(bytes.count, offset + iGhostVTProtocol.inputChunkByteCount)
            let chunk = Array(bytes[offset ..< end])
            try await request(.injectInput) { message in
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, id)
                XPCWire.setData(chunk, iGhostVTWireKey.data, in: message)
            }
            offset = end
        } while offset < bytes.count
    }

    func openSession(command: [String], inheritDirectoryFrom: UInt64?) async throws -> UInt64 {
        guard command.count <= iGhostVTProtocol.maximumCommandArgumentCount else {
            throw ShortcutError.refused(
                String(localized: "Too many arguments. Use at most \(iGhostVTProtocol.maximumCommandArgumentCount)."),
            )
        }
        return try await request(
            .openSession,
            fill: { message in
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.columns, UInt64(iGhostVTProtocol.defaultColumns))
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.rows, UInt64(iGhostVTProtocol.defaultRows))
                if !command.isEmpty {
                    let arguments = xpc_array_create(nil, 0)
                    for argument in command {
                        xpc_array_append_value(arguments, xpc_string_create(argument))
                    }
                    xpc_dictionary_set_value(message, iGhostVTWireKey.command, arguments)
                }
                if let inheritDirectoryFrom {
                    xpc_dictionary_set_uint64(message, iGhostVTWireKey.inheritDirectoryFrom, inheritDirectoryFrom)
                }
            },
            decode: { reply in
                xpc_dictionary_get_uint64(reply, iGhostVTWireKey.sessionID)
            }
        )
    }

    /// Synchronously detaches before returning so an immediately following tab attach won't race `cancel()` and hit `sessionBusy`.
    func detachSession(_ id: UInt64) async throws {
        try await request(.detachSession) {
            xpc_dictionary_set_uint64($0, iGhostVTWireKey.sessionID, id)
        }
    }

    /// Closes the session and polls until it leaves `listSessions` (SIGHUP reply arrives before exit completes).
    func closeSession(_ id: UInt64, timeout: TimeInterval = 5) async throws {
        AppLog.info(.tabs, "shortcut ends session \(id)")
        try await request(.closeSession) {
            xpc_dictionary_set_uint64($0, iGhostVTWireKey.sessionID, id)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try await !(listSessions().contains { $0.id == id }) {
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw ShortcutError.sessionLingered
    }

    func waitForPrompt(_ id: UInt64, timeout: TimeInterval) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let session = try await session(id)
            if session.foregroundIsShell == true {
                return true
            }
            if !(Date() < deadline) {
                return false
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    // MARK: - Requests

    @discardableResult
    private func request(
        _ operation: iGhostVTOperation,
        fill: (xpc_object_t) -> Void = { _ in },
    ) async throws -> Bool {
        try await request(operation, fill: fill, decode: { _ in true })
    }

    private func request<T: Sendable>(
        _ operation: iGhostVTOperation,
        fill: (xpc_object_t) -> Void = { _ in },
        decode: @escaping @Sendable (xpc_object_t) -> T,
    ) async throws -> T {
        guard let link = lock.withLock({ self.link }) else {
            throw ShortcutError.daemonUnreachable
        }
        let message = XPCWire.message(operation)
        fill(message)

        let outcome = FinishOnce()
        return try await withCheckedThrowingContinuation { continuation in
            queue.asyncAfter(deadline: .now() + Self.requestTimeout) {
                if outcome.finish() {
                    continuation.resume(throwing: ShortcutError.timedOut)
                }
            }
            link.send(message) { reply in
                let result = Self.decodeReply(reply, decode: decode)
                guard outcome.finish() else { return }
                continuation.resume(with: result)
            }
        }
    }

    private static func decodeReply<T>(
        _ reply: xpc_object_t,
        decode: (xpc_object_t) -> T,
    ) -> Result<T, ShortcutError> {
        guard let code = XPCWire.validReplyCode(of: reply) else {
            return .failure(.daemonUnreachable)
        }
        switch code {
        case .success:
            return .success(decode(reply))
        case .unknownSession:
            return .failure(.unknownSession)
        case .sessionBusy:
            return .failure(.sessionBusy)
        case .sessionLimitReached:
            return .failure(.sessionLimitReached)
        case .inputBacklog:
            return .failure(.inputBacklog)
        case .spawnFailed:
            if let detail = XPCWire.string(iGhostVTWireKey.errorMessage, in: reply), !detail.isEmpty {
                return .failure(.refused(detail))
            }
            return .failure(.spawnFailed)
        case .handshakeRequired, .unsupportedVersion:
            return .failure(.daemonUnreachable)
        case .invalidRequest, .operationFailed:
            if let detail = XPCWire.string(iGhostVTWireKey.errorMessage, in: reply), !detail.isEmpty {
                return .failure(.refused(detail))
            }
            return .failure(.timedOut)
        }
    }

    // MARK: - Reply decoding

    private static func bool(_ object: xpc_object_t, _ key: String) -> Bool? {
        guard let value = xpc_dictionary_get_value(object, key),
              xpc_get_type(value) == iGhostVTXPC.typeBool else { return nil }
        return xpc_bool_get_value(value)
    }

    private static func sessions(in reply: xpc_object_t) -> [ShortcutSession] {
        guard let array = xpc_dictionary_get_value(reply, iGhostVTWireKey.sessions),
              xpc_get_type(array) == iGhostVTXPC.typeArray
        else { return [] }
        var rows: [ShortcutSession] = []
        for index in 0 ..< xpc_array_get_count(array) {
            let row = xpc_array_get_value(array, index)
            guard xpc_get_type(row) == iGhostVTXPC.typeDictionary else { continue }
            rows.append(ShortcutSession(
                id: xpc_dictionary_get_uint64(row, iGhostVTWireKey.sessionID),
                title: XPCWire.string(iGhostVTWireKey.title, in: row) ?? "shell",
                columns: UInt16(truncatingIfNeeded: xpc_dictionary_get_uint64(row, iGhostVTWireKey.columns)),
                rows: UInt16(truncatingIfNeeded: xpc_dictionary_get_uint64(row, iGhostVTWireKey.rows)),
                isAttached: xpc_dictionary_get_bool(row, iGhostVTWireKey.isAttached),
                processName: XPCWire.string(iGhostVTWireKey.processName, in: row),
                foregroundIsShell: bool(row, iGhostVTWireKey.foregroundIsShell),
                currentDirectory: XPCWire.string(iGhostVTWireKey.currentDirectory, in: row),
            ))
        }
        return rows
    }
}

private final class FinishOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var isFinished = false

    func finish() -> Bool {
        lock.withLock {
            guard !isFinished else { return false }
            isFinished = true
            return true
        }
    }
}
