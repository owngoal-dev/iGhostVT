import Darwin
import Dispatch
import Foundation
import os

/// Owns live `PTYSession`s independently of peer lifetimes so disconnects detach rather than kill shells.
final class SessionRegistry {
    private let queue: DispatchQueue
    private var sessions: [UInt64: PTYSession] = [:]
    private var attachments: [UInt64: PeerSession] = [:]
    private var holders: [UInt64: String] = [:]
    private var closing: Set<UInt64> = []
    private var watchers: [ObjectIdentifier: PeerSession] = [:]
    private var sessionIDs = SessionIDReservation()
    private var childExitSignal: DispatchSourceSignal?
    private var isOutputPaused = false

    var isEmpty: Bool {
        sessions.isEmpty
    }

    init(queue: DispatchQueue) {
        self.queue = queue
        // Authoritative reaper under NOTE_EXIT: SIGCHLD arrives once children are waitable (SIGCHLD stays SIG_DFL).
        let signalSource = DispatchSource.makeSignalSource(signal: SIGCHLD, queue: queue)
        signalSource.setEventHandler { [weak self] in
            guard let self else { return }
            for session in sessions.values {
                session.reapIfExited()
            }
        }
        signalSource.activate()
        childExitSignal = signalSource
    }

    struct Summary {
        var id: UInt64
        var title: String
        var columns: UInt16
        var rows: UInt16
        var isAttached: Bool
        var holder: String?
        var processName: String
        var isForegroundShell: Bool
        var currentDirectory: String?
        var attributes: [String: String]
    }

    var summaries: [Summary] {
        sessions.values
            .sorted { $0.id < $1.id }
            .map {
                Summary(
                    id: $0.id,
                    title: $0.command.first.map { path in
                        (path as NSString).lastPathComponent
                    } ?? "shell",
                    columns: $0.columns,
                    rows: $0.rows,
                    isAttached: attachments[$0.id] != nil || holders[$0.id] != nil,
                    holder: holders[$0.id],
                    processName: $0.foregroundProcessName,
                    isForegroundShell: $0.isForegroundShell,
                    currentDirectory: $0.currentDirectory,
                    attributes: $0.attributes,
                )
            }
    }

    func session(_ id: UInt64) -> PTYSession? {
        sessions[id]
    }

    func open(
        command requestedCommand: [String],
        shell requestedShell: String? = nil,
        environment requestedEnvironment: [String: String],
        columns: UInt16,
        rows: UInt16,
        inheritDirectoryFrom sourceSessionID: UInt64? = nil,
        startDirectory: String? = nil,
    ) throws -> PTYSession {
        guard sessions.count < iGhostVTProtocol.maximumSessions else {
            throw iGhostVTFailure(
                .sessionLimitReached,
                "You already have \(sessions.count) terminals open. Close one and try again.",
            )
        }
        let plan = try resolvePlan(command: requestedCommand, shell: requestedShell)
        let requestedDirectory = sourceSessionID.flatMap(inheritableDirectory)
            ?? startDirectory.flatMap(enterableDirectory)
        let id = sessionIDs.take()

        let session = try PTYSession(
            id: id,
            command: plan.command,
            environment: plan.environment.merging(requestedEnvironment) { _, client in client },
            columns: clamp(columns, fallback: iGhostVTProtocol.defaultColumns, limit: iGhostVTProtocol.maximumColumns),
            rows: clamp(rows, fallback: iGhostVTProtocol.defaultRows, limit: iGhostVTProtocol.maximumRows),
            credentials: plan.credentials,
            workingDirectory: requestedDirectory ?? plan.workingDirectory,
            fallbackWorkingDirectory: requestedDirectory == nil ? nil : plan.workingDirectory,
            queue: queue,
        )
        sessions[id] = session
        DaemonLog.sessions.info(
            "session \(id) spawned \(plan.command.first ?? "?", privacy: .public), \(self.sessions.count)/\(iGhostVTProtocol.maximumSessions) held",
        )
        DaemonFileLog.log(
            "session \(id) spawned \(plan.command.first ?? "?")"
                + (requestedDirectory.map { " in \($0)" } ?? "")
                + (sourceSessionID.map { " (from session \($0))" } ?? "")
                + ", \(self.sessions.count)/\(iGhostVTProtocol.maximumSessions) held",
        )
        begin(session)
        return session
    }

    var handoff: [PTYSession.Handoff] {
        sessions.values.sorted { $0.id < $1.id }.map { session in
            var record = session.handoff
            record.isClosing = closing.contains(session.id) ? true : nil
            record.holder = holders[session.id]
            return record
        }
    }

    func resume(_ handoff: [PTYSession.Handoff]) {
        for record in handoff {
            guard let session = PTYSession(resuming: record, queue: queue) else {
                DaemonFileLog.log("session \(record.id) did not come along with its terminal, ended")
                continue
            }
            sessionIDs.skip(past: session.id)
            sessions[session.id] = session
            begin(session)
            if let holder = record.holder {
                keep(session, for: holder)
            }
            if record.isClosing == true {
                endAfterGrace(session)
            }
        }
        DaemonFileLog.log("resumed \(sessions.count) of \(handoff.count) session(s) from the build before")
    }

    /// As long as the remote helper, which a reload ends, keeps the sessions of a device it lost
    /// (`RemoteAccess.reconnectGraceSeconds`).
    private static let returnGracePeriod: DispatchTimeInterval = .seconds(30)

    /// The session stays its device's, with no peer attached, until the device is back or the grace is over.
    private func keep(_ session: PTYSession, for holder: String) {
        let id = session.id
        holders[id] = holder
        queue.asyncAfter(deadline: .now() + Self.returnGracePeriod) { [weak self] in
            guard let self, sessions[id] === session, attachments[id] == nil else { return }
            release(id)
        }
    }

    private func begin(_ session: PTYSession) {
        session.start(
            onOutput: { [weak self] sessionID, data in
                self?.attachments[sessionID]?.deliverOutput(sessionID: sessionID, data: data)
            },
            onExit: { [weak self] sessionID, exitCode in
                self?.handleExit(sessionID: sessionID, exitCode: exitCode)
            },
            onForegroundChange: { [weak self] session in
                self?.attachments[session.id]?.deliverForeground(of: session)
            },
        )
        if isOutputPaused {
            session.setOutputPaused(true)
        }
    }

    func setOutputPaused(_ paused: Bool) {
        guard paused != isOutputPaused else { return }
        isOutputPaused = paused
        for session in sessions.values {
            session.setOutputPaused(paused)
        }
    }

    func attach(
        _ id: UInt64,
        to peer: PeerSession,
        holder: String? = nil,
        takeover: Bool = false,
    ) throws -> PTYSession {
        guard let session = sessions[id] else {
            throw iGhostVTReplyCode.unknownSession
        }
        if let existing = attachments[id], existing !== peer {
            guard takeover else { throw iGhostVTReplyCode.sessionBusy }
            existing.deliverTaken(sessionID: id, holder: holder)
            DaemonFileLog.log("session \(id) taken from peer \(existing.peerID) by peer \(peer.peerID)")
        } else if attachments[id] == nil, let awaited = holders[id], awaited != holder, !takeover {
            throw iGhostVTReplyCode.sessionBusy
        }
        attachments[id] = peer
        holders[id] = holder
        if let holder {
            for watcher in watchers.values {
                watcher.deliverSessionEvent(.sessionOpened, sessionID: id, holder: holder)
            }
        }
        return session
    }

    func holder(of id: UInt64) -> String? {
        holders[id]
    }

    func detach(_ id: UInt64, from peer: PeerSession) {
        guard attachments[id] === peer else { return }
        attachments.removeValue(forKey: id)
        release(id)
    }

    func detachAll(for peer: PeerSession) {
        for (id, attached) in attachments where attached === peer {
            attachments.removeValue(forKey: id)
            release(id)
        }
    }

    private func release(_ id: UInt64) {
        guard let holder = holders.removeValue(forKey: id) else { return }
        for watcher in watchers.values {
            watcher.deliverSessionEvent(.sessionReleased, sessionID: id, holder: holder)
        }
    }

    // MARK: - Watchers

    func addWatcher(_ peer: PeerSession) {
        watchers[ObjectIdentifier(peer)] = peer
    }

    func removeWatcher(_ peer: PeerSession) {
        watchers.removeValue(forKey: ObjectIdentifier(peer))
    }

    private static let closeGracePeriod: DispatchTimeInterval = .seconds(2)

    /// Sends `SIGHUP` then forces teardown after `closeGracePeriod` so shells ignoring `SIGHUP` cannot leak.
    func close(_ id: UInt64) throws {
        guard let session = sessions[id] else {
            DaemonLog.sessions.info("close of session \(id): unknown, already gone")
            throw iGhostVTReplyCode.unknownSession
        }
        DaemonLog.sessions.info("session \(id) close requested, SIGHUP sent")
        holders.removeValue(forKey: id)
        session.terminate()
        endAfterGrace(session)
    }

    private func endAfterGrace(_ session: PTYSession) {
        let id = session.id
        closing.insert(id)
        queue.asyncAfter(deadline: .now() + Self.closeGracePeriod) { [weak self] in
            guard let self, sessions[id] === session else { return }
            handleExit(sessionID: id, exitCode: 128 + SIGKILL)
        }
    }

    // MARK: - Internals

    private func handleExit(sessionID: UInt64, exitCode: Int32) {
        DaemonLog.sessions.info(
            "session \(sessionID) exited with status \(exitCode), \(self.sessions.count - 1) remain",
        )
        DaemonFileLog.log(
            "session \(sessionID) exited with status \(exitCode), \(self.sessions.count - 1) remain",
        )
        let attached = attachments[sessionID]
        attached?.deliverExit(sessionID: sessionID, exitCode: exitCode)
        for watcher in watchers.values where watcher !== attached {
            watcher.deliverExit(sessionID: sessionID, exitCode: exitCode)
        }
        discard(sessionID)
    }

    private func discard(_ id: UInt64) {
        attachments.removeValue(forKey: id)
        holders.removeValue(forKey: id)
        closing.remove(id)
        sessions.removeValue(forKey: id)?.invalidate()
    }

    func inheritableDirectory(from sourceSessionID: UInt64) -> String? {
        sessions[sourceSessionID]?.currentDirectory.flatMap(enterableDirectory)
    }

    /// Sanity check as daemon; the forked child re-validates permissions via `chdir` after dropping privileges.
    func enterableDirectory(_ path: String) -> String? {
        guard path.hasPrefix("/"), path.utf8.count < Int(MAXPATHLEN) else { return nil }
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return path
    }

    private func resolvePlan(command requested: [String], shell requestedShell: String?) throws -> ShellLaunch.Plan {
        if !requested.isEmpty {
            guard let command = ShellLaunch.validate(requested) else {
                throw iGhostVTFailure(
                    .invalidRequest,
                    "Unable to run that command. Check the command and try again.",
                )
            }
            return ShellLaunch.verbatimPlan(command: command)
        }
        if let requestedShell, !requestedShell.isEmpty {
            guard let plan = ShellLaunch.plan(requestedShell: requestedShell) else {
                throw iGhostVTFailure(
                    .invalidRequest,
                    "Unable to run \(requestedShell). Choose another shell in Settings.",
                )
            }
            return plan
        }
        guard let plan = ShellLaunch.plan(requestedShell: nil) else {
            throw iGhostVTFailure(
                .spawnFailed,
                "No usable shell was found. Check the default shell in Settings.",
            )
        }
        return plan
    }

    private func clamp(_ value: UInt16, fallback: UInt16, limit: UInt16) -> UInt16 {
        guard value > 0 else { return fallback }
        return min(value, limit)
    }
}

extension iGhostVTReplyCode: Error {}
