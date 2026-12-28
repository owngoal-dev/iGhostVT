import Darwin
import Dispatch
import Foundation
import notify
import XPC

struct MCPExecResult {
    var output: String
    var exitCode: Int?
    var timedOut: Bool
}

enum MCPBackendError: LocalizedError {
    case daemonUnreachable
    case refused(String)
    /// A command that had started when its device stopped answering, with why and what it had printed.
    case interrupted(String, output: String)

    var errorDescription: String? {
        switch self {
        case .daemonUnreachable:
            "Unable to reach ighostvtd. Open iGhostVT and try again."
        case let .refused(message):
            message
        case let .interrupted(reason, output):
            "\(reason) The command had started and may still finish. Its output so far:\n\(output)"
        }
    }
}

/// `message` is worded for a person running `ighostvt-cli`; what sends them to one of its commands is said here for an
/// MCP client instead.
extension CLIError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .refused(.unknownSession, _):
            "No session with that id. session_list shows them."
        case let .hostNotPaired(selector):
            "No paired host named \(selector). session_list shows them."
        case .versionMismatch:
            "ighostvt-mcp and the terminal daemon are different versions. Quit iGhostVT and open it again, so both start from this install."
        default:
            message
        }
    }
}

/// The terminals an authorized client reaches: every session on this device and on the hosts paired with it.
/// `host` is a paired host's id, name or address; nil is this device.
protocol ShellBackend: AnyObject {
    /// With no `host`, this device's sessions and every paired host's.
    func listSessions(host: String?) throws -> MCPSessionListing
    func openSession(
        host: String?,
        cwd: String?,
        shell: String?,
        command: [String]?,
        env: [String: String]?,
        columns: UInt16?,
        rows: UInt16?,
        showInApp: Bool,
    ) throws -> MCPSessionReference
    func sendInput(session: MCPSessionReference, text: String?, keys: [String]?) throws
    func readSession(_ session: MCPSessionReference, full: Bool) throws -> String
    func closeSession(_ session: MCPSessionReference) throws
    func execCommand(
        host: String?,
        command: String,
        cwd: String?,
        shell: String?,
        env: [String: String]?,
        timeoutMs: Int,
        maxOutputBytes: Int,
    ) throws -> MCPExecResult
}

/// Speaks to `ighostvtd` over XPC and to paired hosts as `ighostvt-cli --host` does, one connection a call.
final class DaemonShellBackend: ShellBackend {
    /// For the paired hosts to answer a list, all at once. One that is off is known within two seconds.
    private static let listingTimeout: TimeInterval = 8

    // MARK: - Sessions

    func listSessions(host selector: String?) throws -> MCPSessionListing {
        if let selector {
            let host = try Self.pairedHost(selector)
            let sessions = try Self.withClient(on: host) { try Self.sessions(over: $0, on: host) }
            return MCPSessionListing(sessions: sessions, hosts: [MCPHostInfo(id: host.id, name: host.displayName)])
        }
        var listing = try MCPSessionListing(
            sessions: Self.withClient(on: nil) { try Self.sessions(over: $0, on: nil) },
            hosts: [],
        )
        let hosts: [PairedRemoteHost]
        switch PairedHostFile.reading(at: AppFiles.pairedHostsURL) {
        case let .hosts(read, _):
            hosts = read
        case .none:
            return listing
        case .unreadable, .damaged:
            listing.hostsFailure = "The list of paired hosts could not be read, so their sessions are missing here."
            return listing
        }
        let answers = Self.sessions(on: hosts)
        for host in hosts {
            var info = MCPHostInfo(id: host.id, name: host.displayName)
            switch answers[host.id] {
            case let .success(sessions):
                listing.sessions += sessions
            case let .failure(error):
                info.failure = error.localizedDescription
            case nil:
                info.failure = CLIError.hostTimedOut(host.displayName).localizedDescription
            }
            listing.hosts.append(info)
        }
        return listing
    }

    func openSession(
        host selector: String?,
        cwd: String?,
        shell: String?,
        command: [String]?,
        env: [String: String]?,
        columns: UInt16?,
        rows: UInt16?,
        showInApp: Bool,
    ) throws -> MCPSessionReference {
        let host = try selector.map(Self.pairedHost)
        guard host == nil || !showInApp else {
            throw MCPBackendError.refused("show_in_app shows a session of this device, not one on a host.")
        }
        let directory = try cwd.map { try Self.startDirectory($0, on: host) }
        return try Self.withClient(on: host) { client in
            let sessionID = try Self.open(
                cwd: directory,
                shell: shell,
                command: command,
                env: env,
                columns: columns ?? iGhostVTProtocol.defaultColumns,
                rows: rows ?? iGhostVTProtocol.defaultRows,
                over: client,
            )
            if showInApp {
                Self.notifyAppToShow(sessionID: sessionID)
            }
            return MCPSessionReference(id: sessionID, host: host?.id)
        }
    }

    func sendInput(session: MCPSessionReference, text: String?, keys: [String]?) throws {
        var bytes: [UInt8] = []
        if let text, !text.isEmpty {
            bytes.append(contentsOf: text.utf8)
        }
        if let keys {
            for key in keys {
                guard let encoded = KeyNames.bytes(for: key) else {
                    throw MCPBackendError.refused("Unknown key name '\(key)'. Supported: \(KeyNames.vocabulary)")
                }
                bytes.append(contentsOf: encoded)
            }
        }
        guard !bytes.isEmpty else { return }

        try Self.withClient(of: session) { client in
            var offset = 0
            while offset < bytes.count {
                let end = min(bytes.count, offset + iGhostVTProtocol.inputChunkByteCount)
                try client.request(.injectInput) { message in
                    xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, session.id)
                    DaemonClient.setData(bytes[offset ..< end], iGhostVTWireKey.data, in: message)
                }
                offset = end
            }
        }
    }

    func readSession(_ session: MCPSessionReference, full: Bool) throws -> String {
        try Self.withClient(of: session) { try Self.text(of: session.id, full: full, over: $0) }
    }

    func closeSession(_ session: MCPSessionReference) throws {
        try Self.withClient(of: session) { try Self.close(session.id, over: $0) }
    }

    func execCommand(
        host selector: String?,
        command: String,
        cwd: String?,
        shell: String?,
        env: [String: String]?,
        timeoutMs: Int,
        maxOutputBytes: Int,
    ) throws -> MCPExecResult {
        let host = try selector.map(Self.pairedHost)
        let directory = try cwd.map { try Self.startDirectory($0, on: host) }
        return try Self.withClient(on: host) { client in
            try Self.execute(
                command,
                cwd: directory,
                shell: (shell?.isEmpty == false) ? shell! : "/bin/sh",
                env: env,
                timeout: TimeInterval(max(500, min(timeoutMs, 300_000))) / 1000,
                maxOutputBytes: max(1024, min(maxOutputBytes, 256 * 1024)),
                over: client,
                on: host,
            )
        }
    }

    /// Runs `command` in a session of its own and watches the screen for its end. A host that stops answering does not
    /// hold the caller past `timeout`, and what the command had printed by then is always given.
    static func execute(
        _ command: String,
        cwd: String?,
        shell: String,
        env: [String: String]?,
        timeout: TimeInterval,
        maxOutputBytes: Int,
        over client: DaemonRequester,
        on host: PairedRemoteHost?,
    ) throws -> MCPExecResult {
        let marker = "__IGHOSTVT_MCP_EXIT_\(OAuthStore.randomURLSafeToken(byteCount: 12))__"
        let sessionID = try open(
            cwd: cwd,
            shell: nil,
            command: execArguments(shell: shell, command: command, marker: marker),
            env: env,
            columns: 160,
            rows: 48,
            over: client,
        )
        var isAnswering = true
        defer { end(sessionID, over: client, on: host, isAnswering: isAnswering) }

        let patience = client.requestTimeout
        let deadline = Date().addingTimeInterval(timeout)
        var transcript = ""
        // Each look carries the whole transcript, over the network for a host.
        let longestPause: UInt32 = host == nil ? 200_000 : 500_000
        var pause: UInt32 = 50000

        func result(_ output: String, exitCode: Int? = nil, timedOut: Bool = false) -> MCPExecResult {
            MCPExecResult(
                output: truncateUTF8(output, maxBytes: maxOutputBytes),
                exitCode: exitCode,
                timedOut: timedOut,
            )
        }

        while true {
            // One look more once the time is up, for what came during the last pause.
            let left = deadline.timeIntervalSinceNow
            client.requestTimeout = min(patience, max(left, 1))
            do {
                transcript = try text(of: sessionID, full: true, over: client)
            } catch CLIError.refused {
                // Session exited before we saw the marker; return whatever we captured.
                return result(transcript)
            } catch {
                isAnswering = false
                guard Date() >= deadline else {
                    throw MCPBackendError.interrupted(
                        error.localizedDescription,
                        output: truncateUTF8(transcript, maxBytes: maxOutputBytes),
                    )
                }
                return result(transcript, timedOut: true)
            }
            if let parsed = extractMarker(from: transcript, marker: marker) {
                return result(parsed.output, exitCode: parsed.exitCode)
            }
            guard left > 0 else {
                return result(transcript, timedOut: true)
            }
            usleep(min(pause, UInt32(left * 1_000_000)))
            pause = min(pause + 25000, longestPause)
        }
    }

    // MARK: - Connecting

    private static func pairedHost(_ selector: String) throws -> PairedRemoteHost {
        try AppFiles.requireUser()
        return try HostSelector.resolve(selector, in: PairedHostFile.read(at: AppFiles.pairedHostsURL).hosts)
    }

    private static func withClient<T>(
        on host: PairedRemoteHost?,
        _ body: (DaemonRequester) throws -> T,
    ) throws -> T {
        guard let host else {
            return try DaemonClient.withConnection(body)
        }
        let client = try RemoteDaemonClient.connect(to: host)
        defer { client.cancel() }
        return try body(client)
    }

    private static func withClient<T>(
        of session: MCPSessionReference,
        _ body: (DaemonRequester) throws -> T,
    ) throws -> T {
        try withClient(on: session.host.map(pairedHost), body)
    }

    // MARK: - Requests

    /// The hosts' answers by host id, all asked at once; one that has not answered in time is left out.
    private static func sessions(on hosts: [PairedRemoteHost]) -> [String: Result<[MCPSessionInfo], Error>] {
        let queue = DispatchQueue(label: "wiki.qaq.ighostvt.mcp.hosts", attributes: .concurrent)
        let group = DispatchGroup()
        let lock = NSLock()
        var answers: [String: Result<[MCPSessionInfo], Error>] = [:]
        for host in hosts {
            queue.async(group: group) {
                let answer = Result { try withClient(on: host) { try sessions(over: $0, on: host) } }
                lock.withLock { answers[host.id] = answer }
            }
        }
        _ = group.wait(timeout: .now() + listingTimeout)
        return lock.withLock { answers }
    }

    private static func sessions(
        over client: DaemonRequester,
        on host: PairedRemoteHost?,
    ) throws -> [MCPSessionInfo] {
        try DaemonClient.sessions(in: client.request(.listSessions)).map { session in
            MCPSessionInfo(
                reference: MCPSessionReference(id: session.id, host: host?.id),
                hostName: host?.displayName,
                title: session.tabTitle ?? session.title,
                columns: session.columns,
                rows: session.rows,
                isAttached: session.isAttached,
                processName: session.processName,
                currentDirectory: session.displayDirectory ?? session.currentDirectory,
                isMCPOwned: session.isMCPOwned,
            )
        }
    }

    private static func open(
        cwd: String?,
        shell: String?,
        command: [String]?,
        env: [String: String]?,
        columns: UInt16,
        rows: UInt16,
        over client: DaemonRequester,
    ) throws -> UInt64 {
        let reply = try client.request(.openSession) { message in
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.columns, UInt64(columns))
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.rows, UInt64(rows))
            if let cwd {
                xpc_dictionary_set_string(message, iGhostVTWireKey.startDirectory, cwd)
            }
            if let shell, !shell.isEmpty {
                xpc_dictionary_set_string(message, iGhostVTWireKey.shell, shell)
            }
            if let env, !env.isEmpty {
                let environment = xpc_dictionary_create(nil, nil, 0)
                for (name, value) in env {
                    xpc_dictionary_set_string(environment, name, value)
                }
                xpc_dictionary_set_value(message, iGhostVTWireKey.environment, environment)
            }
            if let command, !command.isEmpty {
                let arguments = xpc_array_create(nil, 0)
                for argument in command {
                    xpc_array_append_value(arguments, xpc_string_create(argument))
                }
                xpc_dictionary_set_value(message, iGhostVTWireKey.command, arguments)
            }
        }

        let sessionID = xpc_dictionary_get_uint64(reply, iGhostVTWireKey.sessionID)
        _ = try? client.request(.setSessionAttributes) { message in
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
            let attributes = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_string(attributes, iGhostVTSessionAttribute.mcp, "1")
            xpc_dictionary_set_value(message, iGhostVTWireKey.attributes, attributes)
        }
        _ = try? client.request(.detachSession) { message in
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
        }
        return sessionID
    }

    private static func text(of sessionID: UInt64, full: Bool, over client: DaemonRequester) throws -> String {
        let reply = try client.request(.snapshotSession) { message in
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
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
        return full ? renderer.transcriptText() : renderer.screenText()
    }

    private static func close(_ sessionID: UInt64, over client: DaemonRequester) throws {
        try client.request(.closeSession) { message in
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
        }
    }

    /// Closes a command's session. A host whose connection went keeps the session, so it is asked again on a new one,
    /// without holding the command's answer up for it.
    private static func end(
        _ sessionID: UInt64,
        over client: DaemonRequester,
        on host: PairedRemoteHost?,
        isAnswering: Bool,
    ) {
        if isAnswering || host == nil {
            client.requestTimeout = 5
            do {
                try close(sessionID, over: client)
                return
            } catch CLIError.refused {
                // Gone already.
                return
            } catch {}
        }
        guard let host else { return }
        DispatchQueue.global().async {
            try? withClient(on: host) { try close(sessionID, over: $0) }
        }
    }

    // MARK: - Consent

    /// Asks the proxy for a consent request; refused while the app's settings page is closed.
    func beginConsent(clientName: String, redirect: String) throws -> (id: UInt64, code: String) {
        try DaemonClient.withConnection { client in
            let reply = try client.request(.beginMCPConsent) { message in
                xpc_dictionary_set_string(message, iGhostVTWireKey.clientName, clientName)
                xpc_dictionary_set_string(message, iGhostVTWireKey.redirect, redirect)
            }
            let id = xpc_dictionary_get_uint64(reply, iGhostVTWireKey.requestID)
            guard id != 0, let code = DaemonClient.string(reply, iGhostVTWireKey.consentCode) else {
                throw MCPBackendError.daemonUnreachable
            }
            return (id, code)
        }
    }

    func consentState(of id: UInt64) throws -> MCPConsentState {
        try DaemonClient.withConnection { client in
            let reply = try client.request(.mcpConsentState) { message in
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.requestID, id)
            }
            return DaemonClient.string(reply, iGhostVTWireKey.mcpConsent)
                .flatMap(MCPConsentState.init(rawValue:)) ?? .expired
        }
    }

    func authorizedClientsChanged(to count: Int) {
        _ = try? DaemonClient.withConnection { client in
            try client.request(.reportMCPClients) { message in
                xpc_dictionary_set_uint64(message, iGhostVTWireKey.mcpClients, UInt64(max(0, count)))
            }
        }
    }

    /// Holds an open connection to the daemon so it stays resident and this server exits if it dies.
    static func holdDaemon(onLost: @escaping () -> Void) -> Bool {
        let client = DaemonClient()
        client.onLost = onLost
        guard (try? client.connect()) != nil else { return false }
        heldClient = client
        return true
    }

    private static var heldClient: DaemonClient?

    private static func notifyAppToShow(sessionID: UInt64) {
        var token: Int32 = 0
        if notify_register_check(iGhostVTProtocol.showSessionNotification, &token) == NOTIFY_STATUS_OK {
            _ = notify_set_state(token, sessionID)
            _ = notify_post(iGhostVTProtocol.showSessionNotification)
            _ = notify_cancel(token)
        }
    }

    /// Runs `command` in a subshell: one that exits, execs or does not parse
    /// ends that, and the marker is still printed.
    static func execArguments(shell: String, command: String, marker: String) -> [String] {
        // Hold the PTY open after printing the exit marker so fast commands do not
        // close the session before the first snapshot; `closeSession` ends it via SIGHUP.
        let script = """
        __igvt_command=$1
        shift
        (eval "$__igvt_command")
        __igvt_ec=$?
        printf '\\n\(marker):%d\\n' "$__igvt_ec"
        read -r __igvt_hold
        """
        return [shell, "-c", script, shell, command]
    }

    static func extractMarker(from text: String, marker: String) -> (output: String, exitCode: Int)? {
        let prefix = "\(marker):"
        guard let range = text.range(of: prefix, options: .backwards) else { return nil }
        let after = text[range.upperBound...]
        let digits = after.prefix { $0.isNumber || $0 == "-" }
        guard let exitCode = Int(digits) else { return nil }
        var output = String(text[..<range.lowerBound])
        while output.hasSuffix("\n") || output.hasSuffix("\r") {
            output.removeLast()
        }
        return (output, exitCode)
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        let data = Data(text.utf8)
        guard data.count > maxBytes else { return text }
        let tail = data.suffix(maxBytes)
        let decoded = String(decoding: tail, as: UTF8.self)
        return "... [truncated to last \(maxBytes) bytes]\n" + decoded
    }

    private static func startDirectory(_ path: String, on host: PairedRemoteHost?) throws -> String {
        guard host == nil else {
            guard path.hasPrefix("/") else {
                throw MCPBackendError.refused("cwd on a host takes a full path there.")
            }
            return path
        }
        guard let resolved = realpath(path, nil) else {
            throw MCPBackendError.refused("No directory at \(path)")
        }
        defer { free(resolved) }
        var info = stat()
        guard stat(resolved, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw MCPBackendError.refused("Not a directory: \(path)")
        }
        return String(cString: resolved)
    }
}
