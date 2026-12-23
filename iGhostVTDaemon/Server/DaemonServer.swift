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
        executablePath: RuntimeEnvironment.siblingPath(RemoteSupervisor.executableName)
            ?? RemoteSupervisor.executableName,
    )
    private lazy var mcp = MCPSupervisor(
        queue: controlQueue,
        executablePath: RuntimeEnvironment.siblingPath(MCPSupervisor.executableName) ?? MCPSupervisor.executableName,
    )

    private var listener: ServiceListener?
    private var peers: [UInt64: PeerRelay] = [:]
    private var nextPeerID: UInt64 = 1
    private var adopted: IOSupervisor.Kept?
    private let launchPath = RuntimeEnvironment.currentExecutablePath()
    private let launchIdentity: ProcessImage.Identity?
    #if os(macOS)
        private let launchVersion: ReleaseVersion?
        private let peerPolicy = MacPeerPolicy.shared
    #endif

    init(adopting adopted: IOSupervisor.Kept? = nil) {
        self.adopted = adopted
        launchIdentity = launchPath.flatMap(ProcessImage.Identity.init(path:))
        #if os(macOS)
            launchVersion = launchPath.flatMap(MacPeerPolicy.bundleVersion(holding:))
        #endif
    }

    func start() throws {
        try controlQueue.sync {
            guard listener == nil else { return }
            if let kept = adopted {
                adopted = nil
                do {
                    try supervisor.adopt(kept)
                } catch {
                    DaemonFileLog.log(
                        "io pid \(kept.pid) did not come along on descriptor \(kept.descriptor), starting a fresh one"
                    )
                }
            }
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
            let listener = ServiceListener(
                name: iGhostVTProtocol.serviceName,
                queue: controlQueue,
                onConnection: { [weak self] in self?.accept($0) },
                onLost: {
                    DaemonFileLog.log("leaving, for launchd to start a process it hands the service to")
                    DaemonFileLog.flush()
                    exit(EXIT_FAILURE)
                },
            )
            guard listener.start() else {
                throw iGhostVTDaemonError.transportFailure
            }
            self.listener = listener
            remote.startIfEnabled()
            mcp.startIfEnabled()
        }
        DaemonLog.server.info(
            "listening on \(iGhostVTProtocol.serviceName, privacy: .public), pid \(getpid())",
        )
        DaemonFileLog.log(
            "listening on \(iGhostVTProtocol.serviceName), uid \(getuid()) euid \(geteuid())",
        )
    }

    private func accept(_ event: xpc_connection_t) {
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
            mayReloadHelpers: admission.mayReloadHelpers,
            queue: controlQueue,
            supervisor: supervisor,
            remote: remote,
            mcp: mcp,
            reloadHelpers: { [weak self] requester, answer in
                guard let self else { return answer(XPCMessage.reply(.operationFailed), nil) }
                reloadHelpers(for: requester, answer: answer)
            },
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

    // MARK: - Reload

    private func reloadHelpers(
        for requester: UInt64,
        answer: @escaping PeerRelay.ReloadAnswer,
    ) {
        guard !supervisor.isReloading else { return answer(XPCMessage.reply(.operationFailed), nil) }
        guard let listener, let launchPath,
              let installed = ProcessImage.Identity(path: launchPath),
              let installedHelper = ProcessImage.Identity(path: supervisor.executablePath)
        else { return answer(XPCMessage.reply(.operationFailed), nil) }
        let hasOtherBinaries = installed != launchIdentity || installedHelper != supervisor.executableIdentity
        guard hasOtherBinaries else { return answer(Self.reloadReply(reloading: false), nil) }
        if let refusal = judgeInstalled(at: launchPath) {
            DaemonFileLog.log("reload refused: \(refusal)")
            return answer(XPCMessage.reply(.operationFailed), nil)
        }
        DaemonFileLog.log("reload: \(launchPath) is another build now, taking it with io")
        listener.suspend()
        supervisor.reload(keeping: requester) { [self] outcome in
            switch outcome {
            case let .refused(code):
                DaemonFileLog.log("reload: io stayed as it was (reply code \(code.rawValue))")
                listener.resume()
                answer(XPCMessage.reply(code), nil)
            case .unanswered:
                answer(XPCMessage.reply(.operationFailed)) { [self] in
                    listener.resume()
                    supervisor.abandonReload(helperReloaded: false)
                }
            case let .kept(kept):
                if let refusal = judgeRunning(kept.pid) {
                    DaemonFileLog.log("reload: io is ended, \(refusal)")
                    return answer(XPCMessage.reply(.operationFailed)) { [self] in
                        supervisor.discardReloaded(kept)
                        listener.resume()
                    }
                }
                answer(Self.reloadReply(reloading: true)) { [self] in
                    let failure = follow(kept, into: launchPath)
                    DaemonFileLog.log("reload: this process stays as it is, \(failure)")
                    listener.resume()
                    supervisor.abandonReload()
                }
            }
        }
    }

    private static func reloadReply(reloading: Bool) -> xpc_object_t {
        let reply = XPCMessage.reply(.success)
        xpc_dictionary_set_bool(reply, iGhostVTWireKey.reloading, reloading)
        return reply
    }

    private func judgeInstalled(at launchPath: String) -> String? {
        #if os(macOS)
            peerPolicy.judgeReload(
                daemonPath: launchPath,
                helperPath: supervisor.executablePath,
                notOlderThan: launchVersion,
            )
        #else
            DevicePeerPolicy.judgeReload(daemonPath: launchPath, helperPath: supervisor.executablePath)
        #endif
    }

    private func judgeRunning(_ helper: pid_t) -> String? {
        #if os(macOS)
            peerPolicy.judgeRunning(helper)
        #else
            DevicePeerPolicy.judgeRunning(helper, helperPath: supervisor.executablePath)
        #endif
    }

    /// Returns only on failure, with the reason.
    private func follow(_ kept: IOSupervisor.Kept, into launchPath: String) -> String {
        guard supervisor.holds(kept) else {
            return "io pid \(kept.pid) is no longer the one this process runs"
        }
        if let refusal = judgeInstalled(at: launchPath) {
            return refusal
        }
        ChildLauncher.end([remote.helperProcessID, mcp.serverProcessID])
        DaemonFileLog.log("reload: taking \(launchPath), io stays pid \(kept.pid)")
        DaemonFileLog.flush()
        let failure = ProcessImage.replace(
            executablePath: launchPath,
            arguments: [launchPath, IOWire.adoptArgument, kept.argument],
            keeping: [kept.descriptor],
        )
        return "\(launchPath) did not start (\(String(cString: strerror(failure))))"
    }
}
