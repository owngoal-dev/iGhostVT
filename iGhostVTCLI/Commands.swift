import Darwin
import Foundation
import notify
import XPC

/// One-shot session subcommands (never attach, so open app tabs stay intact).
enum Commands {
    static func list() throws {
        let client = try DaemonTarget.connect()
        defer { client.cancel() }
        let sessions = try DaemonClient.sessions(in: client.request(.listSessions))
        guard !sessions.isEmpty else { return }

        var table: [[String]] = [["SID", "PROCESS", "SIZE", "ATTACHED", "LOCK", "CWD"]]
        for session in sessions {
            table.append([
                String(session.id),
                session.processName ?? session.title,
                "\(session.columns)x\(session.rows)",
                session.isAttached ? "yes" : "no",
                session.lock ?? "-",
                session.listedDirectory,
            ])
        }
        printTable(table)
    }

    static func capture(sessionID: UInt64, full: Bool) throws {
        let client = try DaemonTarget.connect()
        defer { client.cancel() }
        let reply = try client.request(.snapshotSession) {
            xpc_dictionary_set_uint64($0, iGhostVTWireKey.sessionID, sessionID)
        }
        let columns = UInt16(truncatingIfNeeded: xpc_dictionary_get_uint64(reply, iGhostVTWireKey.columns))
        let rows = UInt16(truncatingIfNeeded: xpc_dictionary_get_uint64(reply, iGhostVTWireKey.rows))
        let renderer = ScreenRenderer(
            columns: columns == 0 ? iGhostVTProtocol.defaultColumns : columns,
            rows: rows == 0 ? iGhostVTProtocol.defaultRows : rows,
        )
        if let replay = DaemonClient.data(reply, iGhostVTWireKey.data) {
            renderer.feed(replay)
        }
        let text = full ? renderer.transcriptText() : renderer.screenText()
        if !text.isEmpty {
            print(text)
        }
    }

    static func send(sessionID: UInt64, input: [UInt8]) throws {
        let client = try DaemonTarget.connect()
        defer { client.cancel() }
        // Empty input is a no-op: the daemon rejects zero-length `data`.
        guard !input.isEmpty else { return }
        var offset = 0
        repeat {
            let end = min(input.count, offset + iGhostVTProtocol.inputChunkByteCount)
            try client.request(.injectInput) { message in
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
                DaemonClient.setData(input[offset ..< end], iGhostVTWireKey.data, in: message)
            }
            offset = end
        } while offset < input.count
    }

    static func new(command: [String], options: NewOptions) throws {
        let isRemote = DaemonTarget.hostSelector != nil
        var directory = options.directory
        if let given = directory {
            if isRemote {
                guard given.hasPrefix("/") else { throw CLIError.usage("--cwd on a host takes a full path there.") }
            } else {
                directory = try canonicalDirectory(given)
            }
        }
        let client = try DaemonTarget.connect()
        defer { client.cancel() }
        if let source = options.directorySessionID {
            // Daemon silently falls back to home for missing ids; validate explicitly.
            let sessions = try DaemonClient.sessions(in: client.request(.listSessions))
            guard sessions.contains(where: { $0.id == source }) else {
                throw CLIError.refused(.unknownSession, nil)
            }
        }
        let reply = try client.request(.openSession) { message in
            xpc_dictionary_set_uint64(
                message,
                iGhostVTWireKey.columns,
                UInt64(options.columns ?? iGhostVTProtocol.defaultColumns)
            )
            xpc_dictionary_set_uint64(
                message,
                iGhostVTWireKey.rows,
                UInt64(options.rows ?? iGhostVTProtocol.defaultRows)
            )
            if let directory {
                xpc_dictionary_set_string(message, iGhostVTWireKey.startDirectory, directory)
            }
            if let source = options.directorySessionID {
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.inheritDirectoryFrom, source)
            }
            if !options.environment.isEmpty {
                let environment = xpc_dictionary_create(nil, nil, 0)
                for (name, value) in options.environment {
                    xpc_dictionary_set_string(environment, name, value)
                }
                xpc_dictionary_set_value(message, iGhostVTWireKey.environment, environment)
            }
            if let shell = options.shell {
                xpc_dictionary_set_string(message, iGhostVTWireKey.shell, shell)
            }
            guard !command.isEmpty else { return }
            let arguments = xpc_array_create(nil, 0)
            for argument in command {
                xpc_array_append_value(arguments, xpc_string_create(argument))
            }
            xpc_dictionary_set_value(message, iGhostVTWireKey.command, arguments)
        }
        let sessionID = xpc_dictionary_get_uint64(reply, iGhostVTWireKey.sessionID)
        if let lock = options.lock {
            try client.request(.setSessionAttributes) { message in
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
                let attributes = xpc_dictionary_create(nil, nil, 0)
                xpc_dictionary_set_string(attributes, iGhostVTSessionAttribute.lock, lock)
                xpc_dictionary_set_value(message, iGhostVTWireKey.attributes, attributes)
            }
        }
        if isRemote || options.attaches {
            // Detach explicitly so a remote host (which holds sessions after disconnect)
            // or the local app can attach immediately.
            try client.request(.detachSession) {
                xpc_dictionary_set_uint64($0, iGhostVTWireKey.sessionID, sessionID)
            }
        }
        print(sessionID)
        fflush(stdout)
        if options.attaches {
            try attachInApp(sessionID: sessionID, client: client)
        }
    }

    private static func canonicalDirectory(_ path: String) throws -> String {
        guard let resolved = realpath(path, nil) else { throw CLIError.usage("No directory at \(path).") }
        defer { free(resolved) }
        var info = stat()
        guard stat(resolved, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw CLIError.usage("No directory at \(path).")
        }
        return String(cString: resolved)
    }

    static func attachInApp(sessionID: UInt64) throws {
        let client = try DaemonTarget.connect()
        defer { client.cancel() }
        try attachInApp(sessionID: sessionID, client: client)
    }

    /// Re-posts until attached in case a concurrent `app attach` overwrites the notification state.
    private static func attachInApp(sessionID: UInt64, client: DaemonRequester) throws {
        func session() throws -> SessionSummary {
            let sessions = try DaemonClient.sessions(in: client.request(.listSessions))
            guard let session = sessions.first(where: { $0.id == sessionID }) else {
                throw CLIError.refused(.unknownSession, nil)
            }
            return session
        }
        _ = try session()
        var token: Int32 = 0
        guard notify_register_check(iGhostVTProtocol.showSessionNotification, &token) == NOTIFY_STATUS_OK else {
            throw CLIError.appDidNotAttach
        }
        defer { notify_cancel(token) }
        let deadline = Date().addingTimeInterval(5)
        var nextPost = Date.distantPast
        while true {
            if Date() >= nextPost {
                notify_set_state(token, sessionID)
                notify_post(iGhostVTProtocol.showSessionNotification)
                nextPost = Date().addingTimeInterval(1.5)
            }
            usleep(100_000)
            if try session().isAttached {
                return
            }
            guard Date() < deadline else { throw CLIError.appDidNotAttach }
        }
    }

    static func kill(sessionID: UInt64) throws {
        let client = try DaemonTarget.connect()
        defer { client.cancel() }
        try client.request(.closeSession) {
            xpc_dictionary_set_uint64($0, iGhostVTWireKey.sessionID, sessionID)
        }
        // `closeSession` only sends SIGHUP; wait until the shell actually exits.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let sessions = try DaemonClient.sessions(in: client.request(.listSessions))
            if !sessions.contains(where: { $0.id == sessionID }) {
                return
            }
            usleep(100_000)
        }
        throw CLIError.sessionLingered(sessionID)
    }
}

/// Prints rows as columns two spaces apart, the first row a header.
func printTable(_ table: [[String]]) {
    guard let header = table.first else { return }
    let widths = (0 ..< header.count).map { column in table.map { $0[column].count }.max() ?? 0 }
    for row in table {
        var line = ""
        for (column, field) in row.enumerated() {
            line += field
            // Pad by `Character` count rather than `padding(toLength:)` (which measures UTF-16 units).
            if column < row.count - 1 {
                line += String(repeating: " ", count: max(0, widths[column] + 2 - field.count))
            }
        }
        print(line.trimmedTrailingSpaces())
    }
}

/// Writes all bytes to `fd`, retrying `EINTR`; leaves `errno` intact on failure.
func writeAll(fd: Int32, bytes: UnsafeRawBufferPointer) -> Bool {
    guard let base = bytes.baseAddress else { return true }
    var offset = 0
    while offset < bytes.count {
        let written = Darwin.write(fd, base + offset, bytes.count - offset)
        if written < 0, errno == EINTR { continue }
        guard written > 0 else { return false }
        offset += written
    }
    return true
}

private extension String {
    func trimmedTrailingSpaces() -> String {
        var text = self
        while text.hasSuffix(" ") {
            text.removeLast()
        }
        return text
    }
}
