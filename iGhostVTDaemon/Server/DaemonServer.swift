import Darwin
import Dispatch
import os
import XPC

enum iGhostVTDaemonError: Error {
    case transportFailure
}

/// Demand-launched Mach service proxy (`KeepAlive = {SuccessfulExit = false}`).
/// Holds no sessions or buffers (6 MB jetsam cap on device); `IOSupervisor` owns `ighostvtd-io`.
final class DaemonServer {
    private let controlQueue = DispatchQueue(
        label: "wiki.qaq.ighostvt.daemon.control",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem,
    )
    private let authenticator = PeerAuthenticator()
    private lazy var supervisor = IOSupervisor(
        queue: controlQueue,
        executablePath: RuntimeEnvironment.siblingPath(IOWire.executableName) ?? IOWire.executableName,
    )
    private lazy var remote = RemoteSupervisor(
        queue: controlQueue,
        executablePath: RuntimeEnvironment.siblingPath(RemoteSupervisor.executableName) ?? RemoteSupervisor.executableName,
    )
    private lazy var mcp = MCPSupervisor(
        queue: controlQueue,
        executablePath: RuntimeEnvironment.siblingPath(MCPSupervisor.executableName) ?? MCPSupervisor.executableName,
    )

    private var listener: xpc_connection_t?
    private var peers: [UInt64: PeerRelay] = [:]
    private var nextPeerID: UInt64 = 1

    func start() throws {
        guard listener == nil else { return }
        if !supervisor.isRunning {
            try supervisor.start()
        }
        let remote = remote
        authenticator.remoteHelper = { [weak remote] in
            guard let remote else { return nil }
            return (remote.helperProcessID, remote.executablePath)
        }
        let mcp = mcp
        authenticator.mcpServer = { [weak mcp] in
            guard let mcp else { return nil }
            return (mcp.serverProcessID, mcp.executablePath)
        }
        guard let listener = iGhostVTProtocol.serviceName.withCString({
            ighostvtCreateMachServiceListener(
                $0,
                controlQueue,
                PrivateSystemConstant.machServiceListener,
            )
        }) else {
            throw iGhostVTDaemonError.transportFailure
        }
        self.listener = listener

        xpc_connection_set_event_handler(listener) { [weak self] event in
            autoreleasepool {
                self?.accept(event)
            }
        }
        xpc_connection_activate(listener)
        remote.startIfEnabled()
        mcp.startIfEnabled()
        DaemonLog.server.info(
            "listening on \(iGhostVTProtocol.serviceName, privacy: .public), pid \(getpid())",
        )
        DaemonFileLog.log(
            "listening on \(iGhostVTProtocol.serviceName), uid \(getuid()) euid \(geteuid())",
        )
    }

    private func accept(_ event: xpc_object_t) {
        guard xpc_get_type(event) == iGhostVTXPC.typeConnection else { return }
        guard let admission = authenticator.authenticate(event) else {
            DaemonFileLog.log("peer rejected, connection canceled")
            xpc_connection_cancel(event)
            return
        }
        let clientPID = admission.pid

        let peerID = nextPeerID
        nextPeerID &+= 1
        let peer = PeerRelay(
            peerID: peerID,
            connection: event,
            clientPID: clientPID,
            isRemoteHelper: admission.isRemoteHelper,
            mcpSender: admission.isMCPServer ? .server : (admission.isApp ? .app : .otherClient),
            queue: controlQueue,
            supervisor: supervisor,
            remote: remote,
            mcp: mcp,
        ) { [weak self] peer in
            self?.peerInvalidated(peer)
        }
        peers[peerID] = peer
        peer.activate()
        DaemonLog.server.info("peer \(clientPID) connected as \(peerID), \(self.peers.count) peer(s)")
        DaemonFileLog.log(
            "peer \(clientPID) connected as peer \(peerID)"
                + (admission.isRemoteHelper ? " (remote helper)" : "")
                + (admission.isMCPServer ? " (MCP server)" : "") + ", \(peers.count) peer(s)",
        )
    }

    private func peerInvalidated(_ peer: PeerRelay) {
        peers.removeValue(forKey: peer.peerID)
        DaemonLog.server.info("peer gone, \(self.peers.count) peer(s) remain")
        DaemonFileLog.log("peer \(peer.peerID) gone, \(peers.count) peer(s) remain")
    }
}
