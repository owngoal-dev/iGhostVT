import Dispatch
import XPC

/// Relays one authenticated XPC peer to `IOSupervisor`, routing remote/MCP management operations to their supervisors
/// and gating privileged operations away from network-facing helpers (`ighostvtd-remote`, `ighostvt-mcp`).
final class PeerRelay: IOPeer {
    typealias ReloadAnswer = (_ reply: xpc_object_t, _ afterwards: (() -> Void)?) -> Void
    typealias Reloader = (_ requester: UInt64, _ answer: @escaping ReloadAnswer) -> Void

    let peerID: UInt64
    private let connection: xpc_connection_t
    private let clientPID: Int32
    private let isRemoteHelper: Bool
    private let mcpSender: MCPSupervisor.Sender
    private let mayReloadHelpers: Bool
    private let queue: DispatchQueue
    private let supervisor: IOSupervisor
    private let remote: RemoteSupervisor
    private let mcp: MCPSupervisor
    private let reloadHelpers: Reloader
    private let onInvalidate: (PeerRelay) -> Void
    private var isValid = true
    private var isSuspended = false
    private var afterReloadReply: (() -> Void)?
    private static let reloadReplyPatience: DispatchTimeInterval = .seconds(2)

    init(
        peerID: UInt64,
        connection: xpc_connection_t,
        clientPID: Int32,
        isRemoteHelper: Bool,
        mcpSender: MCPSupervisor.Sender,
        mayReloadHelpers: Bool,
        queue: DispatchQueue,
        supervisor: IOSupervisor,
        remote: RemoteSupervisor,
        mcp: MCPSupervisor,
        reloadHelpers: @escaping Reloader,
        onInvalidate: @escaping (PeerRelay) -> Void,
    ) {
        self.peerID = peerID
        self.connection = connection
        self.clientPID = clientPID
        self.isRemoteHelper = isRemoteHelper
        self.mcpSender = mcpSender
        self.mayReloadHelpers = mayReloadHelpers
        self.queue = queue
        self.supervisor = supervisor
        self.remote = remote
        self.mcp = mcp
        self.reloadHelpers = reloadHelpers
        self.onInvalidate = onInvalidate
    }

    func activate() {
        xpc_connection_set_target_queue(connection, queue)
        xpc_connection_set_event_handler(connection) { [weak self] event in
            autoreleasepool {
                self?.handle(event)
            }
        }
        xpc_connection_activate(connection)
        // Register after activation so an initial input-backpressure suspend lands on an active connection.
        supervisor.register(self)
    }

    private func runAfterReloadReply() {
        guard let afterwards = afterReloadReply else { return }
        afterReloadReply = nil
        afterwards()
    }

    private func handle(_ event: xpc_object_t) {
        let type = xpc_get_type(event)
        if type == iGhostVTXPC.typeError {
            invalidate()
            return
        }
        guard type == iGhostVTXPC.typeDictionary, isValid else { return }

        let reply = xpc_dictionary_create_reply(event)
        let operationCode = xpc_dictionary_get_uint64(event, iGhostVTWireKey.operation)
        let isNetworkHelper = isRemoteHelper || mcpSender == .server
        let isManagement = Self.isRemoteManagement(operationCode)
            || operationCode == iGhostVTOperation.shutdown.rawValue
            || operationCode == iGhostVTOperation.reloadHelpers.rawValue
            || (mcpSender == .server && operationCode == iGhostVTOperation.hostUpdate.rawValue)
            || (isRemoteHelper && MCPSupervisor.isMCPOperation(operationCode))
        if isNetworkHelper, isManagement {
            DaemonFileLog.log("peer \(peerID): a network helper sent operation \(operationCode), refused")
            if let reply {
                XPCMessage.stampReply(reply, code: .invalidRequest)
                xpc_connection_send_message(connection, reply)
            }
            return
        }
        if Self.isRemoteManagement(operationCode) {
            remote.handle(event) { [weak self] result in
                guard let self, isValid, let reply else { return }
                IOCodec.copyEntries(from: result, into: reply)
                xpc_connection_send_message(connection, reply)
            }
            return
        }
        if operationCode == iGhostVTOperation.reloadHelpers.rawValue {
            guard mayReloadHelpers else {
                DaemonFileLog.log("peer \(peerID): operation \(operationCode) is not this client's to ask, refused")
                if let reply {
                    XPCMessage.stampReply(reply, code: .invalidRequest)
                    xpc_connection_send_message(connection, reply)
                }
                return
            }
            reloadHelpers(peerID) { [weak self] result, afterwards in
                guard let self, isValid, let reply else {
                    afterwards?()
                    return
                }
                IOCodec.copyEntries(from: result, into: reply)
                xpc_connection_send_message(connection, reply)
                guard let afterwards else { return }
                afterReloadReply = afterwards
                xpc_connection_send_barrier(connection) { self.runAfterReloadReply() }
                queue.asyncAfter(deadline: .now() + Self.reloadReplyPatience) { self.runAfterReloadReply() }
            }
            return
        }
        if MCPSupervisor.isMCPOperation(operationCode) {
            let result = mcp.handle(event, from: mcpSender)
            if let reply {
                IOCodec.copyEntries(from: result, into: reply)
                xpc_connection_send_message(connection, reply)
            }
            return
        }
        let isGoodbye = operationCode == iGhostVTOperation.goodbye.rawValue
        supervisor.forward(from: self, message: event, wantsReply: reply != nil) { [weak self] result in
            guard let self, isValid else { return }
            if let reply {
                IOCodec.copyEntries(from: result, into: reply)
                xpc_connection_send_message(connection, reply)
            }
            if isGoodbye {
                queue.async { [weak self] in self?.invalidate() }
            }
        }
        if isGoodbye, reply == nil {
            queue.async { [weak self] in self?.invalidate() }
        }
    }

    private static func isRemoteManagement(_ code: UInt64) -> Bool {
        (iGhostVTOperation.remoteStatus.rawValue ... iGhostVTOperation.setRelayConfiguration.rawValue).contains(code)
    }

    // MARK: - IOPeer

    func deliver(event: xpc_object_t) {
        guard isValid else { return }
        var byteCount = 0
        if xpc_dictionary_get_uint64(event, iGhostVTWireKey.event) == iGhostVTEvent.output.rawValue {
            var length = 0
            if xpc_dictionary_get_data(event, iGhostVTWireKey.data, &length) != nil {
                byteCount = length
            }
        }
        xpc_connection_send_message(connection, event)
        guard byteCount > 0 else { return }
        supervisor.willSend(byteCount, to: peerID)
        let peerID = peerID
        let supervisor = supervisor
        xpc_connection_send_barrier(connection) {
            supervisor.didSend(byteCount, to: peerID)
        }
    }

    func suspend() {
        guard isValid, !isSuspended else { return }
        isSuspended = true
        xpc_connection_suspend(connection)
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        xpc_connection_resume(connection)
    }

    func cutConnection(reason: String) {
        guard isValid else { return }
        DaemonFileLog.log("peer \(peerID) (pid \(clientPID)) cut: \(reason)")
        invalidate()
    }

    private func invalidate() {
        guard isValid else { return }
        isValid = false
        // libxpc traps if a suspended connection is released without a balancing resume.
        resume()
        supervisor.peerGone(peerID)
        xpc_connection_cancel(connection)
        onInvalidate(self)
    }
}
