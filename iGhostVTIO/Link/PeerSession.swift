import Darwin
import Dispatch
import Foundation
import os
import XPC

/// One relayed client peer inside `ighostvtd-io`, attaching to sessions owned by `SessionRegistry`.
final class PeerSession {
    let peerID: UInt64
    private let queue: DispatchQueue
    private let registry: SessionRegistry
    private unowned let host: IOHost

    private var didHandshake = false
    private var attachedSessionIDs: Set<UInt64> = []
    private var isValid = true

    init(peerID: UInt64, queue: DispatchQueue, registry: SessionRegistry, host: IOHost) {
        self.peerID = peerID
        self.queue = queue
        self.registry = registry
        self.host = host
    }

    // MARK: - Output toward the client

    func deliverOutput(sessionID: UInt64, data: Data) {
        guard isValid else { return }
        let message = XPCMessage.sessionEvent(.output, sessionID: sessionID)
        data.withUnsafeBytes { buffer in
            if let base = buffer.baseAddress {
                xpc_dictionary_set_data(message, iGhostVTWireKey.data, base, buffer.count)
            }
        }
        host.send(.event, peer: peerID, tag: 0, message: message)
    }

    func deliverExit(sessionID: UInt64, exitCode: Int32) {
        guard isValid else { return }
        let message = XPCMessage.sessionEvent(.sessionExit, sessionID: sessionID)
        xpc_dictionary_set_int64(message, iGhostVTWireKey.exitCode, Int64(exitCode))
        host.send(.event, peer: peerID, tag: 0, message: message)
        attachedSessionIDs.remove(sessionID)
    }

    func deliverTaken(sessionID: UInt64, holder: String?) {
        attachedSessionIDs.remove(sessionID)
        deliverSessionEvent(.sessionTaken, sessionID: sessionID, holder: holder)
    }

    func deliverSessionEvent(_ kind: iGhostVTEvent, sessionID: UInt64, holder: String?) {
        guard isValid else { return }
        let message = XPCMessage.sessionEvent(kind, sessionID: sessionID)
        if let holder {
            xpc_dictionary_set_string(message, iGhostVTWireKey.holder, holder)
        }
        host.send(.event, peer: peerID, tag: 0, message: message)
    }

    func deliverForeground(of session: PTYSession) {
        guard isValid else { return }
        let message = XPCMessage.sessionEvent(.processName, sessionID: session.id)
        Self.setForegroundProcess(
            name: session.foregroundProcessName,
            isShell: session.isForegroundShell,
            in: message,
        )
        Self.setDirectory(session.reportedDirectory, in: message)
        host.send(.event, peer: peerID, tag: 0, message: message)
    }

    private static func setForegroundProcess(name: String, isShell: Bool, in message: xpc_object_t) {
        xpc_dictionary_set_string(message, iGhostVTWireKey.processName, name)
        xpc_dictionary_set_bool(message, iGhostVTWireKey.foregroundIsShell, isShell)
    }

    private static func setDirectory(_ path: String?, in message: xpc_object_t) {
        guard let path else { return }
        xpc_dictionary_set_string(message, iGhostVTWireKey.currentDirectory, path)
        if let display = displaySpelling(of: path) {
            xpc_dictionary_set_string(message, iGhostVTWireKey.displayDirectory, display)
        }
    }

    /// Test home (`~`) before `@jb` because roothide's home sits inside the jbroot.
    private static func displaySpelling(of path: String) -> String? {
        if let home = ShellLaunch.sessionHomeDirectory,
           let spelled = RuntimeEnvironment.spelling(of: path, under: home, as: "~")
        {
            return spelled
        }
        return RuntimeEnvironment.displaySpelling(of: path)
    }

    // MARK: - Requests from the client

    func handle(_ message: xpc_object_t, tag: UInt64) {
        guard isValid else { return }
        let reply: xpc_object_t? = tag != 0 ? xpc_dictionary_create(nil, nil, 0) : nil
        let outcome = process(message, reply: reply, tag: tag)
        if let reply {
            XPCMessage.stampReply(reply, code: outcome.code)
            host.send(.reply, peer: peerID, tag: tag, message: reply)
        }
        switch outcome.then {
        case .nothing:
            break
        case .closePeer:
            host.removePeer(peerID)
        case .exitProcess:
            host.exitAfterShutdown()
        }
    }

    private struct Outcome {
        enum Follow {
            case nothing
            case closePeer
            case exitProcess
        }

        let code: iGhostVTReplyCode
        let then: Follow

        init(_ code: iGhostVTReplyCode, then: Follow = .nothing) {
            self.code = code
            self.then = then
        }
    }

    private func process(_ message: xpc_object_t, reply: xpc_object_t?, tag: UInt64) -> Outcome {
        guard xpc_dictionary_get_uint64(message, iGhostVTWireKey.version) == iGhostVTProtocol.version else {
            return Outcome(.unsupportedVersion)
        }
        guard let operation = iGhostVTOperation(
            rawValue: xpc_dictionary_get_uint64(message, iGhostVTWireKey.operation),
        ) else {
            return Outcome(.invalidRequest)
        }
        guard didHandshake || operation == .hello else {
            return Outcome(.handshakeRequired)
        }

        switch operation {
        case .hello:
            didHandshake = true
            if xpc_dictionary_get_bool(message, iGhostVTWireKey.watchSessions) {
                registry.addWatcher(self)
            }
            if let reply, let updates = host.updater.updatesItself {
                xpc_dictionary_set_bool(reply, iGhostVTWireKey.selfUpdating, updates)
            }
            return Outcome(.success)
        case .listSessions:
            return Outcome(listSessions(into: reply))
        case .listShells:
            return Outcome(listShells(into: reply))
        case .openSession:
            return Outcome(openSession(message, reply: reply))
        case .attachSession:
            return Outcome(attachSession(message, reply: reply))
        case .detachSession:
            return Outcome(detachSession(message))
        case .write:
            return Outcome(writeToSession(message, requireAttached: true))
        case .resize:
            return Outcome(resize(message))
        case .closeSession:
            return Outcome(closeSession(message))
        case .snapshotSession:
            return Outcome(snapshotSession(message, reply: reply))
        case .injectInput:
            return Outcome(writeToSession(message, requireAttached: false))
        case .setSessionAttributes:
            return Outcome(setSessionAttributes(message))
        case .uploadFile:
            return Outcome(uploadFile(message, reply: reply))
        case .hostUpdate:
            return Outcome(hostUpdate(message, reply: reply))
        case .goodbye:
            return Outcome(.success, then: .closePeer)
        case .shutdown:
            guard registry.isEmpty, host.uploads.isEmpty, !host.updater.isBusy else { return Outcome(.sessionBusy) }
            DaemonFileLog.log("peer \(peerID) shutdown with nothing held")
            return Outcome(.success, then: .exitProcess)
        case .reloadHelpers:
            guard peerID == IOWire.supervisorPeer else { return Outcome(.invalidRequest) }
            return Outcome(host.reload(answering: tag))
        case .remoteStatus, .setRemoteAccess, .beginPairing, .endPairing, .revokeRemoteDevice, .setHostName,
             .setRelayConfiguration, .pairStart, .pairFinish, .ping,
             .mcpStatus, .setMCPServer, .setMCPConsentWindow, .mcpConsentRequests, .answerMCPConsent,
             .beginMCPConsent, .mcpConsentState, .forgetMCPClients, .reportMCPClients:
            // Handled by the proxy or remote helper; never relayed here.
            return Outcome(.invalidRequest)
        }
    }

    private func listSessions(into reply: xpc_object_t?) -> iGhostVTReplyCode {
        guard let reply else { return .success }
        let summaries = registry.summaries
        let array = xpc_array_create(nil, 0)
        for summary in summaries {
            let entry = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_uint64(entry, iGhostVTWireKey.sessionID, summary.id)
            xpc_dictionary_set_string(entry, iGhostVTWireKey.title, summary.title)
            xpc_dictionary_set_uint64(entry, iGhostVTWireKey.columns, UInt64(summary.columns))
            xpc_dictionary_set_uint64(entry, iGhostVTWireKey.rows, UInt64(summary.rows))
            xpc_dictionary_set_bool(entry, iGhostVTWireKey.isAttached, summary.isAttached)
            if let holder = summary.holder {
                xpc_dictionary_set_string(entry, iGhostVTWireKey.holder, holder)
            }
            Self.setForegroundProcess(
                name: summary.processName,
                isShell: summary.isForegroundShell,
                in: entry,
            )
            Self.setDirectory(summary.currentDirectory, in: entry)
            Self.setAttributes(summary.attributes, in: entry)
            xpc_array_append_value(array, entry)
        }
        xpc_dictionary_set_value(reply, iGhostVTWireKey.sessions, array)
        return .success
    }

    private func listShells(into reply: xpc_object_t?) -> iGhostVTReplyCode {
        guard let reply else { return .success }
        let array = xpc_array_create(nil, 0)
        for path in ShellLaunch.availableShellPaths {
            xpc_array_append_value(array, xpc_string_create(path))
        }
        xpc_dictionary_set_value(reply, iGhostVTWireKey.shells, array)
        if let automatic = ShellLaunch.automaticShellPath {
            xpc_dictionary_set_string(reply, iGhostVTWireKey.automaticShell, automatic)
        }
        return .success
    }

    private func openSession(_ message: xpc_object_t, reply: xpc_object_t?) -> iGhostVTReplyCode {
        guard attachedSessionIDs.count < iGhostVTProtocol.maximumSessionsPerPeer else {
            return .sessionLimitReached
        }
        let command = stringArray(message, key: iGhostVTWireKey.command)
        let shell = xpc_dictionary_get_string(message, iGhostVTWireKey.shell).map { String(cString: $0) }
        let environment = stringDictionary(message, key: iGhostVTWireKey.environment)
        let columns = UInt16(truncatingIfNeeded: xpc_dictionary_get_uint64(message, iGhostVTWireKey.columns))
        let rows = UInt16(truncatingIfNeeded: xpc_dictionary_get_uint64(message, iGhostVTWireKey.rows))
        let inheritDirectoryFrom = optionalUInt64(message, key: iGhostVTWireKey.inheritDirectoryFrom)
        let startDirectory = xpc_dictionary_get_string(message, iGhostVTWireKey.startDirectory)
            .map { String(cString: $0) }
        let holder = Self.holder(in: message)

        DaemonFileLog.log("peer \(peerID) openSession \(columns)x\(rows)")
        do {
            let session = try registry.open(
                command: command,
                shell: shell,
                environment: environment,
                columns: columns,
                rows: rows,
                inheritDirectoryFrom: inheritDirectoryFrom,
                startDirectory: startDirectory,
            )
            _ = try registry.attach(session.id, to: self, holder: holder)
            attachedSessionIDs.insert(session.id)
            if let reply {
                xpc_dictionary_set_uint64(reply, iGhostVTWireKey.sessionID, session.id)
                Self.setForegroundProcess(
                    name: session.foregroundProcessName,
                    isShell: session.isForegroundShell,
                    in: reply,
                )
                Self.setDirectory(session.currentDirectory, in: reply)
                Self.setAttributes(session.attributes, in: reply)
                xpc_dictionary_set_uint64(reply, iGhostVTWireKey.outputOffset, session.outputOffset)
            }
            return .success
        } catch let failure as iGhostVTFailure {
            DaemonLog.sessions.error(
                "open for peer \(self.peerID) failed: \(failure.message, privacy: .public)",
            )
            DaemonFileLog.log("open for peer \(peerID) failed: \(failure.message)")
            if let reply {
                xpc_dictionary_set_string(reply, iGhostVTWireKey.errorMessage, failure.message)
            }
            return failure.code
        } catch let code as iGhostVTReplyCode {
            DaemonLog.sessions.error(
                "open for peer \(self.peerID) failed: reply code \(code.rawValue)",
            )
            return code
        } catch {
            return .spawnFailed
        }
    }

    private func attachSession(_ message: xpc_object_t, reply: xpc_object_t?) -> iGhostVTReplyCode {
        let id = xpc_dictionary_get_uint64(message, iGhostVTWireKey.sessionID)
        do {
            let session = try registry.attach(
                id,
                to: self,
                holder: Self.holder(in: message),
                takeover: xpc_dictionary_get_bool(message, iGhostVTWireKey.takeover),
            )
            attachedSessionIDs.insert(id)
            var replayNote = ""
            if let reply {
                replayNote = Self.describe(
                    session,
                    into: reply,
                    resumingFrom: optionalUInt64(message, key: iGhostVTWireKey.outputOffset),
                )
            }
            // Trigger redraw after building the replay so repainted output arrives after this reply.
            session.redrawForeground()
            DaemonLog.sessions.info("peer \(self.peerID) attached session \(id)")
            DaemonFileLog.log("peer \(self.peerID) attached session \(id)\(replayNote)")
            return .success
        } catch let code as iGhostVTReplyCode {
            DaemonLog.sessions.error(
                "attach session \(id) for peer \(self.peerID) failed: reply code \(code.rawValue)",
            )
            DaemonFileLog.log("attach session \(id) for peer \(peerID) failed: reply code \(code.rawValue)")
            if code == .sessionBusy, let reply, let holder = registry.holder(of: id) {
                xpc_dictionary_set_string(reply, iGhostVTWireKey.holder, holder)
            }
            return code
        } catch {
            return .operationFailed
        }
    }

    private func detachSession(_ message: xpc_object_t) -> iGhostVTReplyCode {
        let id = xpc_dictionary_get_uint64(message, iGhostVTWireKey.sessionID)
        registry.detach(id, from: self)
        attachedSessionIDs.remove(id)
        DaemonLog.sessions.info("peer \(self.peerID) detached session \(id)")
        return .success
    }

    /// `requireAttached` is true for interactive `write` and false for CLI `injectInput`.
    private func writeToSession(_ message: xpc_object_t, requireAttached: Bool) -> iGhostVTReplyCode {
        let id = xpc_dictionary_get_uint64(message, iGhostVTWireKey.sessionID)
        guard !requireAttached || attachedSessionIDs.contains(id), let session = registry.session(id) else {
            return .unknownSession
        }
        guard let input = Self.inputData(in: message) else { return .invalidRequest }
        if !requireAttached {
            DaemonFileLog.log("peer \(peerID) injectInput \(input.count) byte(s) into session \(id)")
        }
        let paste = xpc_dictionary_get_uint64(message, iGhostVTWireKey.paste)
        guard session.write(input, paste: paste) else {
            if requireAttached {
                DaemonFileLog.log(
                    "peer \(peerID) write of \(input.count) byte(s) refused: session \(id) holds \(session.pendingInputByteCount) byte(s) its program has not read",
                )
            }
            return .inputBacklog
        }
        return .success
    }

    private func snapshotSession(_ message: xpc_object_t, reply: xpc_object_t?) -> iGhostVTReplyCode {
        let id = xpc_dictionary_get_uint64(message, iGhostVTWireKey.sessionID)
        guard let session = registry.session(id) else { return .unknownSession }
        if let reply {
            _ = Self.describe(session, into: reply, resumingFrom: nil)
        }
        return .success
    }

    private static func describe(
        _ session: PTYSession,
        into reply: xpc_object_t,
        resumingFrom offset: UInt64?
    ) -> String {
        xpc_dictionary_set_uint64(reply, iGhostVTWireKey.columns, UInt64(session.columns))
        xpc_dictionary_set_uint64(reply, iGhostVTWireKey.rows, UInt64(session.rows))
        setForegroundProcess(
            name: session.foregroundProcessName,
            isShell: session.isForegroundShell,
            in: reply,
        )
        setDirectory(session.currentDirectory, in: reply)
        setAttributes(session.attributes, in: reply)
        let replay: Data
        let note: String
        switch session.replay(resumingFrom: offset) {
        case let .continuation(data):
            replay = data
            note = ", continuing from \(offset ?? 0) (\(data.count) byte(s) missed)"
            xpc_dictionary_set_bool(reply, iGhostVTWireKey.outputResumed, true)
        case let .rebuilt(data, endsInTransfer):
            replay = data
            note = ", replay rebuilt (\(data.count) byte(s)\(endsInTransfer ? ", a transfer still running" : "")"
                + (offset.map { "; \($0) was out of reach" } ?? "") + ")"
            if endsInTransfer {
                xpc_dictionary_set_bool(reply, iGhostVTWireKey.transferUnderway, true)
            }
        }
        xpc_dictionary_set_uint64(reply, iGhostVTWireKey.outputOffset, session.outputOffset)
        replay.withUnsafeBytes { buffer in
            if let base = buffer.baseAddress, !replay.isEmpty {
                xpc_dictionary_set_data(reply, iGhostVTWireKey.data, base, buffer.count)
            }
        }
        return note
    }

    /// Deliberately not gated on attachment so CLI/detached tabs can still update attributes.
    private func setSessionAttributes(_ message: xpc_object_t) -> iGhostVTReplyCode {
        let id = xpc_dictionary_get_uint64(message, iGhostVTWireKey.sessionID)
        guard let session = registry.session(id) else { return .unknownSession }
        guard let attributes = Self.sessionAttributes(in: message) else {
            DaemonFileLog.log(
                "peer \(peerID) setSessionAttributes on session \(id) refused: malformed or over the limit"
            )
            return .invalidRequest
        }
        // Keys alone, and only as they change: a title is private, and a spinner in one turns every second.
        if attributes.keys != session.attributes.keys {
            DaemonFileLog.log("peer \(peerID) set session \(id) attributes \(attributes.keys.sorted())")
        }
        session.attributes = attributes
        return .success
    }

    private func hostUpdate(_ message: xpc_object_t, reply: xpc_object_t?) -> iGhostVTReplyCode {
        let snapshot = host.updater.request(
            check: xpc_dictionary_get_bool(message, iGhostVTWireKey.updateCheck),
            install: xpc_dictionary_get_bool(message, iGhostVTWireKey.updateInstall),
            cancel: xpc_dictionary_get_bool(message, iGhostVTWireKey.updateCancel),
        )
        guard let reply else { return .success }
        xpc_dictionary_set_string(reply, iGhostVTWireKey.updateState, snapshot.state.rawValue)
        xpc_dictionary_set_string(reply, iGhostVTWireKey.appVersion, snapshot.installedVersion)
        #if os(macOS)
            xpc_dictionary_set_bool(reply, iGhostVTWireKey.updateKeepsSessions, true)
        #endif
        if let latest = snapshot.latestVersion {
            xpc_dictionary_set_string(reply, iGhostVTWireKey.updateVersion, latest)
        }
        if let progress = snapshot.progress {
            let permille = UInt64((min(max(progress, 0), 1) * 1000).rounded(.down))
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.updateProgress, permille)
        }
        if let message = snapshot.message {
            xpc_dictionary_set_string(reply, iGhostVTWireKey.errorMessage, message)
        }
        return .success
    }

    private func uploadFile(_ message: xpc_object_t, reply: xpc_object_t?) -> iGhostVTReplyCode {
        let uploads = host.uploads
        let requestedID = optionalUInt64(message, key: iGhostVTWireKey.upload)
        if let name = xpc_dictionary_get_string(message, iGhostVTWireKey.fileName) {
            guard let size = optionalUInt64(message, key: iGhostVTWireKey.fileSize), requestedID != 0 else {
                return .invalidRequest
            }
            switch uploads.begin(name: String(cString: name), size: size, requestedID: requestedID) {
            case let .success(begun):
                if let reply {
                    xpc_dictionary_set_uint64(reply, iGhostVTWireKey.upload, begun.id)
                    xpc_dictionary_set_string(reply, iGhostVTWireKey.path, begun.path)
                    xpc_dictionary_set_uint64(reply, iGhostVTWireKey.offset, 0)
                }
                return .success
            case let .failure(failure):
                if let reply {
                    xpc_dictionary_set_string(reply, iGhostVTWireKey.errorMessage, failure.message)
                }
                return failure.code
            }
        }
        guard let id = requestedID else { return .invalidRequest }
        if xpc_dictionary_get_bool(message, iGhostVTWireKey.cancel) {
            uploads.cancel(id)
            return .success
        }
        guard xpc_dictionary_get_value(message, iGhostVTWireKey.data) != nil else {
            guard let received = uploads.received(id) else { return .unknownSession }
            if let reply {
                xpc_dictionary_set_uint64(reply, iGhostVTWireKey.offset, received)
            }
            return .success
        }
        guard let data = Self.inputData(in: message),
              data.count <= iGhostVTProtocol.uploadChunkByteCount * 2,
              let offset = optionalUInt64(message, key: iGhostVTWireKey.offset)
        else { return .invalidRequest }
        let result = uploads.write(id, offset: offset, data: data)
        if let reply, let received = uploads.received(id) {
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.offset, received)
        }
        switch result {
        case .success:
            return .success
        case let .failure(code):
            return code
        }
    }

    private static func sessionAttributes(in message: xpc_object_t) -> [String: String]? {
        guard let dictionary = xpc_dictionary_get_value(message, iGhostVTWireKey.attributes),
              xpc_get_type(dictionary) == iGhostVTXPC.typeDictionary
        else { return nil }
        var values: [String: String] = [:]
        var byteCount = 0
        var isValid = true
        xpc_dictionary_apply(dictionary) { key, value in
            guard xpc_get_type(value) == iGhostVTXPC.typeString,
                  let string = xpc_string_get_string_ptr(value)
            else {
                isValid = false
                return false
            }
            byteCount += strlen(key) + xpc_string_get_length(value)
            guard values.count < iGhostVTProtocol.maximumSessionAttributeCount,
                  byteCount <= iGhostVTProtocol.maximumSessionAttributeByteCount
            else {
                isValid = false
                return false
            }
            values[String(cString: key)] = String(cString: string)
            return true
        }
        return isValid ? values : nil
    }

    /// Always emitted (empty when unset) so clients can distinguish daemons supporting attributes from older ones.
    private static func setAttributes(_ attributes: [String: String], in message: xpc_object_t) {
        let dictionary = xpc_dictionary_create(nil, nil, 0)
        for (key, value) in attributes {
            xpc_dictionary_set_string(dictionary, key, value)
        }
        xpc_dictionary_set_value(message, iGhostVTWireKey.attributes, dictionary)
    }

    private static func inputData(in message: xpc_object_t) -> Data? {
        var count = 0
        guard let bytes = xpc_dictionary_get_data(message, iGhostVTWireKey.data, &count),
              count <= iGhostVTProtocol.maximumMessageDataByteCount
        else {
            return nil
        }
        return Data(bytes: bytes, count: count)
    }

    private func resize(_ message: xpc_object_t) -> iGhostVTReplyCode {
        let id = xpc_dictionary_get_uint64(message, iGhostVTWireKey.sessionID)
        guard attachedSessionIDs.contains(id), let session = registry.session(id) else {
            return .unknownSession
        }
        let columns = xpc_dictionary_get_uint64(message, iGhostVTWireKey.columns)
        let rows = xpc_dictionary_get_uint64(message, iGhostVTWireKey.rows)
        guard columns > 0, columns <= UInt64(iGhostVTProtocol.maximumColumns),
              rows > 0, rows <= UInt64(iGhostVTProtocol.maximumRows)
        else {
            return .invalidRequest
        }
        session.resize(columns: UInt16(columns), rows: UInt16(rows))
        return .success
    }

    /// Deliberately not gated on attachment so tabs whose link dropped can still close their shells.
    private func closeSession(_ message: xpc_object_t) -> iGhostVTReplyCode {
        let id = xpc_dictionary_get_uint64(message, iGhostVTWireKey.sessionID)
        DaemonFileLog.log("peer \(peerID) closeSession \(id)")
        do {
            try registry.close(id)
            attachedSessionIDs.remove(id)
            return .success
        } catch let code as iGhostVTReplyCode {
            return code
        } catch {
            return .operationFailed
        }
    }

    func invalidate() {
        guard isValid else { return }
        isValid = false
        registry.removeWatcher(self)
        registry.detachAll(for: self)
        attachedSessionIDs.removeAll()
    }

    // MARK: - Wire helpers

    private static func holder(in message: xpc_object_t) -> String? {
        guard let value = xpc_dictionary_get_string(message, iGhostVTWireKey.holder) else { return nil }
        let holder = String(String(cString: value).prefix(64))
        return holder.isEmpty ? nil : holder
    }

    /// Distinguishes an absent key from an explicit 0.
    private func optionalUInt64(_ message: xpc_object_t, key: String) -> UInt64? {
        guard let value = xpc_dictionary_get_value(message, key),
              xpc_get_type(value) == iGhostVTXPC.typeUInt64 else { return nil }
        return xpc_uint64_get_value(value)
    }

    private func stringArray(_ message: xpc_object_t, key: String) -> [String] {
        guard let array = xpc_dictionary_get_value(message, key),
              xpc_get_type(array) == iGhostVTXPC.typeArray else { return [] }
        // Keep all elements intact so `ShellLaunch.validate` rejects oversized commands instead of truncating.
        var values: [String] = []
        for index in 0 ..< xpc_array_get_count(array) {
            guard let value = xpc_array_get_string(array, index) else { continue }
            values.append(String(cString: value))
        }
        return values
    }

    private func stringDictionary(_ message: xpc_object_t, key: String) -> [String: String] {
        guard let dictionary = xpc_dictionary_get_value(message, key),
              xpc_get_type(dictionary) == iGhostVTXPC.typeDictionary else { return [:] }
        var values: [String: String] = [:]
        xpc_dictionary_apply(dictionary) { entryKey, entryValue in
            if xpc_get_type(entryValue) == iGhostVTXPC.typeString,
               let string = xpc_string_get_string_ptr(entryValue)
            {
                values[String(cString: entryKey)] = String(cString: string)
            }
            return true
        }
        return values
    }
}
