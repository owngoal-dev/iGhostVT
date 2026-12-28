import Darwin
import Dispatch
import Foundation
import XPC

/// `API_UNAVAILABLE(ios)` in the SDK; declared directly so the CLI does not link `iGhostVTDaemonShared`.
@_silgen_name("xpc_connection_create_mach_service")
private func ighostvtCreateMachServiceConnection(
    _ name: UnsafePointer<CChar>,
    _ queue: DispatchQueue?,
    _ flags: UInt64,
) -> xpc_connection_t?

enum CLIError: Error {
    case usage(String)
    case daemonUnreachable
    case timedOut
    case versionMismatch
    case refused(iGhostVTReplyCode, String?)
    case sessionLingered(UInt64)
    case appDidNotAttach
    case sessionsNotKept(String)
    case runAsRoot
    case remoteAccessOff
    case remoteAccessStuck(String?)
    case pairingClosed
    case storeFailed(String)
    case relayUnsupported
    case remoteAsRoot
    case noPairedHosts
    case hostNotPaired(String)
    case hostAmbiguous(String, [String])
    case hostNotFound(String, [String])
    case hostUnreachable(String, [String])
    case hostTimedOut(String)
    case hostLost(String)
    case hostVersion(String, String)
    case pairingFailed(String)
    /// The drop zone cannot be used: no relay, an older one, a refusal.
    case dropUnavailable(String)
    /// A drop zone transfer went wrong.
    case dropFailed(String)

    var exitCode: Int32 {
        switch self {
        case .usage: 64
        case .daemonUnreachable, .timedOut, .versionMismatch, .relayUnsupported, .appDidNotAttach: 69
        case .hostUnreachable, .hostTimedOut, .hostLost, .hostVersion: 69
        case .runAsRoot, .remoteAsRoot: 77
        case .noPairedHosts, .hostNotPaired, .hostAmbiguous, .hostNotFound: 64
        case .refused, .sessionLingered, .remoteAccessOff, .remoteAccessStuck, .pairingClosed, .storeFailed: 1
        case .pairingFailed, .dropFailed, .sessionsNotKept: 1
        case .dropUnavailable: 69
        }
    }

    var message: String {
        switch self {
        case let .usage(text):
            return text
        case .daemonUnreachable:
            return "The terminal daemon is not running. Open iGhostVT and try again."
        case .timedOut:
            return "The terminal daemon did not respond in time. Try again."
        case .versionMismatch:
            return "ighostvt-cli and the terminal daemon are different versions. Quit iGhostVT and open it again, so the daemon restarts from this install."
        case let .refused(code, detail):
            if let detail, !detail.isEmpty {
                return detail
            }
            switch code {
            case .unknownSession: return "No session with that id. Run `ighostvt-cli list` to see them."
            case .sessionBusy: return "The session is already open in another window."
            case .sessionLimitReached: return "The session limit has been reached. Close a session and try again."
            case .spawnFailed: return "The shell could not be started. Check the default shell in iGhostVT Settings."
            case .handshakeRequired, .unsupportedVersion:
                return "Unable to connect to the terminal daemon. Restart iGhostVT and try again."
            case .invalidRequest: return "The terminal daemon did not accept the request. Try again."
            case .inputBacklog:
                return "The session's program is not reading its input. Wait for it to catch up and try again."
            case .operationFailed, .success: return "The terminal daemon could not complete the request. Try again."
            }
        case let .sessionLingered(id):
            return "Session \(id) did not exit. Try again."
        case .appDidNotAttach:
            return "iGhostVT did not show the session. Open iGhostVT, with a window, and try again."
        case .runAsRoot:
            return "The terminal daemon runs for a user, not for root. Run this as that user: sudo -u <user> ighostvt-cli …"
        case .remoteAccessOff:
            return "Remote access is off. Turn it on with `ighostvt-cli remote on`."
        case let .remoteAccessStuck(detail):
            if let detail, !detail.isEmpty {
                return "Remote access could not start: \(detail)"
            }
            return "Remote access did not start in time. Try again."
        case .pairingClosed:
            return "The pairing window closed before a device paired."
        case let .storeFailed(path):
            return "Unable to write \(path)."
        case .relayUnsupported:
            return "On this device, import the relay file in iGhostVT Settings ▸ Remote Access."
        case .remoteAsRoot:
            return "Paired hosts belong to the user iGhostVT runs as, not to root. Run this as that user."
        case .noPairedHosts:
            return "This device is not paired with any host. Pair with `ighostvt-cli pair <host>`, or in iGhostVT Settings ▸ Remote Access."
        case let .hostNotPaired(selector):
            return "No paired host named \(selector). Run `ighostvt-cli hosts` to see them."
        case let .hostAmbiguous(selector, matches):
            return "More than one host matches \(selector): \(matches.joined(separator: ", ")). Name it by its id."
        case let .hostNotFound(selector, found):
            if found.isEmpty {
                return "No host offering remote access was found on this network or at the relay."
            }
            return "No host named \(selector) was found. Found: \(found.joined(separator: ", "))."
        case let .hostUnreachable(name, reasons):
            let detail = reasons.isEmpty ? "" : " (" + reasons.joined(separator: "; ") + ")"
            return "Unable to reach \(name). Check that remote access is on there, and that this device is on the same network or uses the same relay.\(detail)"
        case let .hostTimedOut(name):
            return "\(name) did not respond in time. Try again."
        case let .hostLost(name):
            return "The connection to \(name) was lost. Try again."
        case let .hostVersion(name, theirs):
            let line = theirs.isEmpty ? "an older iGhostVT" : "iGhostVT \(RemoteAccess.lineDescription(theirs))"
            return "\(name) runs \(line), and this device runs \(RemoteAccess.lineDescription(RemoteAccess.appVersion)). Update both to the same version."
        case let .pairingFailed(message), let .dropUnavailable(message), let .dropFailed(message),
             let .sessionsNotKept(message):
            return message
        }
    }
}

struct SessionSummary {
    var id: UInt64
    var title: String
    var columns: UInt16
    var rows: UInt16
    var isAttached: Bool
    var processName: String?
    var currentDirectory: String?
    /// `@jb`-prefixed path for directories inside a jailbreak bootstrap.
    var displayDirectory: String?
    var lock: String?
    /// What the app shows on the session's tab; nil until a tab has shown it.
    var tabTitle: String?
    var isMCPOwned: Bool

    var listedDirectory: String {
        displayDirectory ?? currentDirectory ?? "-"
    }
}

/// Request target: local `ighostvtd` (`DaemonClient`) or a paired host (`RemoteDaemonClient`).
protocol DaemonRequester: AnyObject {
    /// How long a request waits for its answer.
    var requestTimeout: TimeInterval { get set }

    @discardableResult
    func request(_ operation: iGhostVTOperation, _ fill: (xpc_object_t) -> Void) throws -> xpc_object_t
    func cancel()
}

extension DaemonRequester {
    @discardableResult
    func request(_ operation: iGhostVTOperation) throws -> xpc_object_t {
        try request(operation) { _ in }
    }
}

/// Synchronous one-shot client of `ighostvtd`. Never call from `queue` (replies land there).
final class DaemonClient: DaemonRequester {
    var requestTimeout: TimeInterval = 6

    /// Called on `queue` once the daemon is gone. Set before `connect`; `cancel` does not call it.
    var onLost: (() -> Void)?

    private let queue = DispatchQueue(label: "wiki.qaq.ighostvt.cli.xpc")
    private var connection: xpc_connection_t?

    @discardableResult
    static func withConnection<T>(_ body: (DaemonClient) throws -> T) throws -> T {
        let client = DaemonClient()
        try client.connect()
        defer { client.cancel() }
        return try body(client)
    }

    func connect() throws {
        #if os(macOS)
            // The Mac daemon runs per-user and rejects root.
            guard getuid() != 0 else { throw CLIError.runAsRoot }
        #endif
        guard let connection = iGhostVTProtocol.serviceName.withCString({
            ighostvtCreateMachServiceConnection($0, queue, 0)
        }) else {
            throw CLIError.daemonUnreachable
        }
        xpc_connection_set_event_handler(connection) { [weak self] event in
            guard xpc_get_type(event) == iGhostVTXPC.typeError else { return }
            self?.onLost?()
        }
        xpc_connection_activate(connection)
        self.connection = connection
        do {
            _ = try request(.hello)
        } catch {
            cancel()
            switch error {
            case CLIError.refused, CLIError.timedOut: throw CLIError.daemonUnreachable
            default: throw error
            }
        }
    }

    func cancel() {
        guard let connection else { return }
        self.connection = nil
        queue.sync { onLost = nil }
        xpc_connection_cancel(connection)
    }

    @discardableResult
    func request(_ operation: iGhostVTOperation, _ fill: (xpc_object_t) -> Void) throws -> xpc_object_t {
        guard let connection else { throw CLIError.daemonUnreachable }
        let message = Self.message(operation, fill)

        let done = DispatchSemaphore(value: 0)
        var received: xpc_object_t?
        xpc_connection_send_message_with_reply(connection, message, queue) { reply in
            received = reply
            done.signal()
        }
        guard done.wait(timeout: .now() + requestTimeout) == .success else {
            throw CLIError.timedOut
        }
        guard let reply = received, xpc_get_type(reply) == iGhostVTXPC.typeDictionary else {
            throw CLIError.daemonUnreachable
        }
        return try Self.checked(reply, unreachable: .daemonUnreachable, versionMismatch: .versionMismatch)
    }

    /// The reply, if it says success; the error it stands for otherwise.
    static func checked(
        _ reply: xpc_object_t,
        unreachable: CLIError,
        versionMismatch: @autoclosure () -> CLIError,
    ) throws -> xpc_object_t {
        guard xpc_dictionary_get_uint64(reply, iGhostVTWireKey.version) == iGhostVTProtocol.version,
              let code = iGhostVTReplyCode(rawValue: xpc_dictionary_get_int64(reply, iGhostVTWireKey.code))
        else {
            throw unreachable
        }
        guard code == .success else {
            if code == .unsupportedVersion {
                throw versionMismatch()
            }
            throw CLIError.refused(code, string(reply, iGhostVTWireKey.errorMessage))
        }
        return reply
    }

    static func message(_ operation: iGhostVTOperation, _ fill: (xpc_object_t) -> Void) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.operation, operation.rawValue)
        fill(message)
        return message
    }

    static func setData<B: ContiguousBytes>(_ bytes: B, _ key: String, in dictionary: xpc_object_t) {
        bytes.withUnsafeBytes { buffer in
            // Pass a non-null sentinel for empty data: libxpc treats a null pointer as invalid.
            xpc_dictionary_set_data(
                dictionary,
                key,
                buffer.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!,
                buffer.count,
            )
        }
    }

    // MARK: - Reply decoding

    /// Converts the borrowed C string before `object` can be released.
    static func string(_ object: xpc_object_t, _ key: String) -> String? {
        withExtendedLifetime(object) {
            xpc_dictionary_get_string(object, key).map { String(cString: $0) }
        }
    }

    static func data(_ object: xpc_object_t, _ key: String) -> Data? {
        withExtendedLifetime(object) {
            var count = 0
            guard let bytes = xpc_dictionary_get_data(object, key, &count),
                  count > 0, count <= iGhostVTProtocol.maximumMessageDataByteCount
            else { return nil }
            return Data(bytes: bytes, count: count)
        }
    }

    static func sessions(in reply: xpc_object_t) -> [SessionSummary] {
        guard let array = xpc_dictionary_get_value(reply, iGhostVTWireKey.sessions),
              xpc_get_type(array) == iGhostVTXPC.typeArray
        else { return [] }
        var summaries: [SessionSummary] = []
        for index in 0 ..< xpc_array_get_count(array) {
            let row = xpc_array_get_value(array, index)
            let attributes = xpc_dictionary_get_value(row, iGhostVTWireKey.attributes)
                .flatMap { xpc_get_type($0) == iGhostVTXPC.typeDictionary ? $0 : nil }
            summaries.append(
                SessionSummary(
                    id: xpc_dictionary_get_uint64(row, iGhostVTWireKey.sessionID),
                    title: string(row, iGhostVTWireKey.title) ?? "shell",
                    columns: UInt16(truncatingIfNeeded: xpc_dictionary_get_uint64(row, iGhostVTWireKey.columns)),
                    rows: UInt16(truncatingIfNeeded: xpc_dictionary_get_uint64(row, iGhostVTWireKey.rows)),
                    isAttached: xpc_dictionary_get_bool(row, iGhostVTWireKey.isAttached),
                    processName: string(row, iGhostVTWireKey.processName),
                    currentDirectory: string(row, iGhostVTWireKey.currentDirectory),
                    displayDirectory: string(row, iGhostVTWireKey.displayDirectory),
                    lock: attributes.flatMap { string($0, iGhostVTSessionAttribute.lock) },
                    tabTitle: attributes.flatMap { string($0, iGhostVTSessionAttribute.title) },
                    isMCPOwned: attributes.flatMap { string($0, iGhostVTSessionAttribute.mcp) } != nil,
                ),
            )
        }
        return summaries
    }
}
