import Dispatch
import Foundation
import Network
import XPC

/// Where the command's requests go: `--host`, else this device's daemon.
enum DaemonTarget {
    /// The `--host` given, or `IGHOSTVT_HOST`; nil for this device.
    nonisolated(unsafe) static var hostSelector: String?

    static func connect() throws -> DaemonRequester {
        guard let selector = hostSelector else {
            let client = DaemonClient()
            try client.connect()
            return client
        }
        try AppFiles.requireUser()
        let host = try HostSelector.resolve(selector, in: PairedHostFile.read(at: AppFiles.pairedHostsURL).hosts)
        return try RemoteDaemonClient.connect(to: host)
    }
}

/// One-shot remote client over `ighostvtd-remote` (same TLS-PSK and hello proof as the app).
/// Races last known address, Bonjour, and the relay; first ready handshake wins. Where direct
/// failed or lost to the relay on this network before (`RemotePathFile`, shared with the app),
/// the relay starts with the last known address instead of after it.
final class RemoteDaemonClient: DaemonRequester {
    private static let connectTimeout: TimeInterval = 15
    private static let requestTimeout: TimeInterval = 30
    private static let browseWindow: TimeInterval = 1.5
    private static let relayDelay: TimeInterval = 0.3
    /// For the first path report, which takes well under a millisecond.
    private static let networkWait: TimeInterval = 0.1

    private let host: PairedRemoteHost
    private let relay: RelayConfiguration?
    private let deviceName: String?
    /// The network the device is on as the command starts.
    private let network: String?
    private let pathsURL: URL
    private let queue = DispatchQueue(label: "wiki.qaq.ighostvt.cli.remote")
    private let channel = RemoteRequestChannel()

    // Used on `queue` only.
    private var frames: RemoteFrameConnection?
    private var attempts: [RemoteFrameConnection] = []
    private var relayAttempt: RemoteFrameConnection?
    /// The attempt at the last known address. Only its own failure, or its
    /// losing to the relay despite its head start, is noted against direct.
    private weak var lastAddressAttempt: RemoteFrameConnection?
    private var lastAddressDialledAt = DispatchTime.now()
    /// The last known address, beaten by the relay on the clock alone: it
    /// may lead nowhere, or the host was slow to answer on both paths. It
    /// races on for as long again as it had, or until the command ends, and
    /// is noted against direct only if it is not through by then.
    private var lateDirect: RemoteFrameConnection?
    /// The relay waited out the last known address's head start: it was not
    /// dialled with it, nor early because another attempt had failed.
    private var hadHeadStart = false
    private var failures: [String] = []
    private var browser: HostBrowser?
    private var relayStarted = false
    private var browseOver = false
    private var connectDone: DispatchSemaphore?
    private var connectFailed = false

    private init(host: PairedRemoteHost) {
        self.host = host
        relay = AppFiles.relay()
        deviceName = AppFiles.deviceName()
        network = RemotePathFile.currentNetwork(within: Self.networkWait)
        pathsURL = AppFiles.pairedHostsURL.deletingLastPathComponent().appendingPathComponent(RemotePathFile.fileName)
    }

    static func connect(to host: PairedRemoteHost) throws -> RemoteDaemonClient {
        let client = RemoteDaemonClient(host: host)
        try client.open()
        do {
            try client.request(.hello)
        } catch {
            client.cancel()
            throw error
        }
        return client
    }

    // MARK: - Connecting

    private func open() throws {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            connectDone = done
            start()
        }
        let answered = done.wait(timeout: .now() + Self.connectTimeout) == .success
        let failures = queue.sync { () -> [String]? in
            guard answered, !connectFailed, frames != nil else {
                connectDone = nil
                stopTrying()
                return self.failures
            }
            return nil
        }
        if let failures {
            throw CLIError.hostUnreachable(host.displayName, failures)
        }
    }

    private func start() {
        if let endpoint = host.lastEndpoint {
            if relay != nil, RemotePathFile.relayLeads(to: host, on: network, at: pathsURL) {
                startRelay()
            }
            lastAddressDialledAt = .now()
            lastAddressAttempt = dial(endpoint, label: "\(host.lastAddress ?? "") directly")
        }
        browser = HostBrowser(hostID: host.id, queue: queue) { [weak self] endpoint in
            guard let self, frames == nil else { return }
            dial(endpoint, label: "on this network")
        }
        if relay != nil {
            if attempts.isEmpty {
                startRelay()
            } else {
                queue.asyncAfter(deadline: .now() + Self.relayDelay) { [self] in
                    hadHeadStart = !relayStarted
                    startRelay()
                }
            }
        }
        queue.asyncAfter(deadline: .now() + Self.browseWindow) { [self] in
            browseOver = true
            checkExhausted()
        }
    }

    private func startRelay() {
        guard !relayStarted, frames == nil, connectDone != nil, let relay else { return }
        relayStarted = true
        relayAttempt = dial(relay.endpoint, label: "through the relay")
    }

    @discardableResult
    private func dial(_ endpoint: NWEndpoint, label: String) -> RemoteFrameConnection {
        let parameters = RemoteTLS.parameters(
            keys: [RemoteTLS.Key(identity: Data(host.deviceID.utf8), secret: host.deviceKey)],
            serverName: host.id,
        )
        RemoteNetwork.keepOnLocalNetwork(parameters, to: endpoint)
        let attempt = RemoteFrameConnection(connection: NWConnection(to: endpoint, using: parameters), queue: queue)
        attempt.acceptsCompressedInput = true
        attempt.onReady = { [weak self, weak attempt] in
            guard let self, let attempt else { return }
            won(attempt)
        }
        attempt.onFrame = { [weak self] header, object in
            self?.channel.deliver(header, object)
        }
        attempt.onClosed = { [weak self, weak attempt] reason in
            guard let self, let attempt else { return }
            closed(attempt, label: label, reason: reason)
        }
        attempts.append(attempt)
        attempt.start()
        return attempt
    }

    private func won(_ winner: RemoteFrameConnection) {
        guard frames == nil, let done = connectDone else { return }
        frames = winner
        attempts.removeAll { $0 === winner }
        if winner !== relayAttempt {
            RemotePathFile.noteDirectAnswered(to: host, on: network, at: pathsURL)
        } else if hadHeadStart, let direct = lastAddressAttempt, attempts.contains(where: { $0 === direct }) {
            letRaceOn(direct)
        }
        stopTrying()
        connectDone = nil
        done.signal()
    }

    private func closed(_ attempt: RemoteFrameConnection, label: String, reason: String) {
        if attempt === frames {
            channel.failAll()
            return
        }
        attempts.removeAll { $0 === attempt }
        failures.append("\(label): \(reason)")
        // No point waiting out the head start of a path that is gone.
        startRelay()
        if attempt === lastAddressAttempt {
            RemotePathFile.noteDirectFailed(to: host, on: network, at: pathsURL)
        }
        checkExhausted()
    }

    private func letRaceOn(_ direct: RemoteFrameConnection) {
        attempts.removeAll { $0 === direct }
        lateDirect = direct
        direct.onFrame = nil
        direct.onReady = { [weak self] in
            self?.settleLateDirect(isThrough: true)
        }
        direct.onClosed = { [weak self] _ in
            self?.settleLateDirect(isThrough: false)
        }
        let now = DispatchTime.now()
        let limit = Double(now.uptimeNanoseconds - lastAddressDialledAt.uptimeNanoseconds) / 1e9
        queue.asyncAfter(deadline: now + limit) { [weak self] in
            self?.settleLateDirect(isThrough: false)
        }
    }

    private func settleLateDirect(isThrough: Bool) {
        guard let direct = lateDirect else { return }
        lateDirect = nil
        direct.onReady = nil
        direct.onClosed = nil
        direct.close(reason: isThrough ? "through after the relay" : "not through in time")
        if !isThrough {
            RemotePathFile.noteDirectFailed(to: host, on: network, at: pathsURL)
        }
    }

    /// Every path tried has failed and none is left to try.
    private func checkExhausted() {
        guard frames == nil, let done = connectDone, attempts.isEmpty, browseOver,
              relay == nil || relayStarted
        else { return }
        connectFailed = true
        connectDone = nil
        done.signal()
    }

    private func stopTrying() {
        browser?.cancel()
        browser = nil
        for attempt in attempts {
            attempt.onClosed = nil
            attempt.close(reason: "another path answered first")
        }
        attempts.removeAll()
    }

    // MARK: - Requests

    @discardableResult
    func request(_ operation: iGhostVTOperation, _ fill: (xpc_object_t) -> Void) throws -> xpc_object_t {
        let message = DaemonClient.message(operation, fill)
        let result = channel.send(
            message,
            on: queue,
            timeout: Self.requestTimeout,
            frames: { self.frames },
            prepare: operation == .hello ? { self.prepareHello(message, over: $0) } : nil,
        )
        switch result {
        case let .reply(reply):
            return try DaemonClient.checked(
                reply,
                unreachable: .hostLost(host.displayName),
                versionMismatch: .hostVersion(host.displayName, DaemonClient.string(reply, iGhostVTWireKey.appVersion) ?? ""),
            )
        case .timedOut:
            throw CLIError.hostTimedOut(host.displayName)
        case .closed:
            throw CLIError.hostLost(host.displayName)
        }
    }

    private func prepareHello(_ message: xpc_object_t, over frames: RemoteFrameConnection) -> Bool {
        guard let exporter = RemoteTLS.exporterSecret(of: frames.connection) else { return false }
        let proof = RemoteDeviceProof.make(key: host.deviceKey, exporterSecret: exporter, deviceID: host.deviceID)
        xpc_dictionary_set_string(message, iGhostVTWireKey.deviceID, host.deviceID)
        if let deviceName {
            xpc_dictionary_set_string(message, iGhostVTWireKey.deviceName, deviceName)
        }
        xpc_dictionary_set_string(message, iGhostVTWireKey.appVersion, RemoteAccess.wireVersion)
        RemoteFrameCompression.offer(in: message)
        DaemonClient.setData(proof, iGhostVTWireKey.confirmation, in: message)
        return true
    }

    func cancel() {
        queue.sync {
            settleLateDirect(isThrough: false)
            stopTrying()
            connectDone = nil
            frames?.onClosed = nil
            frames?.close(reason: "done")
            frames = nil
            channel.failAll()
        }
    }
}

enum RemoteRequestResult {
    case reply(xpc_object_t)
    case timedOut
    case closed
}

/// Shared synchronous request/reply routing over `RemoteFrameConnection`.
final class RemoteRequestChannel {
    private var pending: [UInt64: (xpc_object_t?) -> Void] = [:]
    private var nextTag: UInt64 = 1
    private var isClosed = false

    func deliver(_ header: IOWire.Header, _ object: xpc_object_t) {
        guard header.kind == .reply else { return }
        pending.removeValue(forKey: header.tag)?(object)
    }

    func failAll() {
        isClosed = true
        let unanswered = pending
        pending.removeAll()
        for reply in unanswered.values {
            reply(nil)
        }
    }

    func send(
        _ message: xpc_object_t,
        on queue: DispatchQueue,
        timeout: TimeInterval,
        frames: () -> RemoteFrameConnection?,
        prepare: ((RemoteFrameConnection) -> Bool)? = nil,
    ) -> RemoteRequestResult {
        let done = DispatchSemaphore(value: 0)
        let box = ReplyBox()
        let tag: UInt64? = queue.sync {
            guard !isClosed, let connection = frames(), prepare?(connection) ?? true else {
                done.signal()
                return nil
            }
            let tag = nextTag
            nextTag &+= 1
            pending[tag] = { reply in
                box.reply = reply
                done.signal()
            }
            if !connection.send(.request, tag: tag, object: message) {
                pending.removeValue(forKey: tag)
                done.signal()
                return nil
            }
            return tag
        }
        guard done.wait(timeout: .now() + timeout) == .success else {
            if let tag {
                queue.sync { _ = pending.removeValue(forKey: tag) }
            }
            return .timedOut
        }
        guard let reply = box.reply, xpc_get_type(reply) == iGhostVTXPC.typeDictionary else {
            return .closed
        }
        return .reply(reply)
    }
}

private final class ReplyBox: @unchecked Sendable {
    var reply: xpc_object_t?
}
