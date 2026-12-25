import Darwin
import Dispatch
import Foundation
import XPC

/// One-off requests to a daemon over a link of their own, apart from any attached session.
extension XPCDaemonTransport {
    struct SessionSummary: Equatable, Sendable {
        let id: UInt64
        let isAttached: Bool
        var holder: String?
        var processName: String?
        var directory: TerminalDirectory?
        var title: String?
    }

    struct ShellList: Equatable, Sendable {
        let paths: [String]
        /// What starts while no default shell is set; nil from a helper that does not say.
        let automatic: String?
    }

    static func listShells(
        timeout: TimeInterval = 6,
        completion: @escaping @Sendable (ShellList?) -> Void,
    ) {
        DaemonEndpoint.local.request(
            .listShells,
            queueLabel: "\(AppEdition.identifierPrefix).client.list",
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
            queueLabel: "\(AppEdition.identifierPrefix).client.reload",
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
        at endpoint: DaemonEndpoint = .local,
        timeout: TimeInterval = 6,
        completion: @escaping @Sendable ([SessionSummary]?) -> Void,
    ) {
        endpoint.request(
            .listSessions,
            queueLabel: "\(AppEdition.identifierPrefix).client.list",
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

    static func shells(in reply: xpc_object_t) -> ShellList? {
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
        let automatic = XPCWire.string(iGhostVTWireKey.automaticShell, in: reply)
        return ShellList(paths: paths, automatic: automatic.flatMap { $0.hasPrefix("/") ? $0 : nil })
    }

    /// Synchronously kills local sessions (skipping remote-held ones) and waits for them to exit before `applicationWillTerminate` returns.
    static func closeSessionsForQuit(
        _ ids: [UInt64]?,
        timeout: TimeInterval = 3,
    ) {
        let deadline = DispatchTime.now() + timeout
        let queue = DispatchQueue(label: "\(AppEdition.identifierPrefix).client.quit", qos: .userInitiated)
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
        @Sendable func awaitGone(_ targets: Set<UInt64>) {
            list { rows in
                guard let rows else { return finish() }
                if !rows.contains(where: { targets.contains($0.id) }) || DispatchTime.now() >= deadline {
                    return finish()
                }
                queue.asyncAfter(deadline: .now() + .milliseconds(100)) {
                    awaitGone(targets)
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
                    awaitGone(targets)
                }
            }
        }
        _ = done.wait(timeout: deadline)
    }
}
