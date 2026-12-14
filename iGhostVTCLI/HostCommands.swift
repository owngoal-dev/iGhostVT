import CryptoKit
import Darwin
import Dispatch
import Foundation
import Network
import XPC

/// `hosts` and `pair`: reads and updates the app's shared paired-host list.
enum HostCommands {
    static func list() throws {
        try AppFiles.requireUser()
        let hosts = PairedHostFile.read(at: AppFiles.pairedHostsURL).hosts
        guard !hosts.isEmpty else { return }
        var table: [[String]] = [["NAME", "HOST", "ADDRESS", "PAIRED", "LAST SEEN"]]
        for host in hosts {
            table.append([
                host.displayName,
                host.id,
                host.lastAddress ?? "-",
                RemoteCommands.day(host.pairedAt),
                host.lastSeen.map(RemoteCommands.day) ?? "-",
            ])
        }
        printTable(table)
    }

    static func nearby() throws {
        try AppFiles.requireUser()
        let found = HostDiscovery.discover()
        guard !found.isEmpty else { return }
        let paired = Set(PairedHostFile.read(at: AppFiles.pairedHostsURL).hosts.map(\.id))
        var table: [[String]] = [["NAME", "HOST", "ADDRESS", "VERSION", "VIA", "PAIRED"]]
        for host in found {
            table.append([
                host.name,
                host.id,
                host.address ?? "-",
                host.versionName,
                host.viaRelay ? "relay" : "local network",
                paired.contains(host.id) ? "yes" : "no",
            ])
        }
        printTable(table)
    }

    static func pair(selector: String, code: String?) throws {
        try AppFiles.requireUser()
        let found = HostDiscovery.discover()
        let host = try HostSelector.resolve(
            selector,
            in: found,
            id: \.id,
            name: \.name,
            address: \.address,
            notFound: { .hostNotFound(selector, found.map(\.name)) },
        )
        if let reported = RemoteRelease.current?.refusal(of: host.release) {
            throw CLIError.hostVersion(host.name, reported)
        }
        let code = try code ?? readCode(for: host.name)
        guard code.count == RemoteAccess.pairingCodeLength, code.allSatisfy(\.isASCII), code.allSatisfy(\.isNumber) else {
            throw CLIError.usage("A pairing code is \(RemoteAccess.pairingCodeLength) digits.")
        }
        let deviceID = AppFiles.deviceID()
        let paired = try PairingLink.pair(with: host, code: code, deviceID: deviceID, deviceName: AppFiles.deviceName())
        let url = AppFiles.pairedHostsURL
        let saved = PairedHostFile.withLock(at: url) { () -> Bool in
            var hosts = PairedHostFile.read(at: url).hosts
            var record = paired
            // Preserve any user-assigned nickname when re-pairing.
            record.nickname = hosts.first { $0.id == paired.id }?.nickname
            hosts.removeAll { $0.id == paired.id }
            hosts.append(record)
            return PairedHostFile.write(hosts, at: url) != nil
        }
        guard saved == true else { throw CLIError.hostStoreFailed(url.path) }
        print("Paired with \(paired.name) (\(paired.id)).")
    }

    private static func readCode(for name: String) throws -> String {
        if isatty(STDIN_FILENO) != 0 {
            FileHandle.standardError.write(Data("Pairing code shown on \(name): ".utf8))
        }
        guard let line = readLine() else { throw CLIError.usage("No pairing code given.") }
        return line.trimmingCharacters(in: .whitespaces)
    }
}

/// Discovers hosts via Bonjour and the configured relay (Bonjour wins duplicates).
enum HostDiscovery {
    struct Host {
        var id: String
        var name: String
        var address: String?
        /// What it states (`RemoteRelease`); no version from a host older
        /// than the version rule.
        var release: RemoteRelease.Statement
        var endpoint: NWEndpoint
        var viaRelay: Bool

        /// The line it runs, as `nearby` lists it.
        var versionName: String {
            (release.line ?? release.version).flatMap(RemoteRelease.Line.init)?.version ?? "-"
        }
    }

    /// Bonjour answers in well under a second on a network that has the
    /// host; the relay is asked at the same time.
    static func discover(window: TimeInterval = 2) -> [Host] {
        let queue = DispatchQueue(label: "wiki.qaq.ighostvt.cli.discovery")
        var bonjour: [Host] = []
        var relayed: [Host] = []
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteAccess.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { results, _ in
            bonjour = results.compactMap(host(from:))
        }
        browser.start(queue: queue)

        let relayAnswered = DispatchSemaphore(value: 0)
        if let relay = AppFiles.relay() {
            RelayControl.listHosts(configuration: relay, timeout: window + 2) { result in
                queue.async {
                    if case let .success(entries) = result {
                        relayed = entries.map {
                            Host(
                                id: $0.id,
                                name: $0.name,
                                address: nil,
                                release: RemoteRelease.Statement(version: $0.appVersion.isEmpty ? nil : $0.appVersion),
                                endpoint: relay.endpoint,
                                viaRelay: true,
                            )
                        }
                    }
                    relayAnswered.signal()
                }
            }
        } else {
            relayAnswered.signal()
        }
        Thread.sleep(forTimeInterval: window)
        _ = relayAnswered.wait(timeout: .now() + 2)
        return queue.sync {
            browser.cancel()
            let own = AppFiles.ownHostID()
            var seen: Set<String> = []
            return (bonjour + relayed)
                .filter { $0.id != own && seen.insert($0.id).inserted }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    private static func host(from result: NWBrowser.Result) -> Host? {
        guard case let .bonjour(record) = result.metadata,
              let id = record[RemoteAccess.TXTKey.hostID], !id.isEmpty
        else { return nil }
        var name = record[RemoteAccess.TXTKey.hostName] ?? ""
        if name.isEmpty, case let .service(serviceName, _, _, _) = result.endpoint {
            name = serviceName
        }
        return Host(
            id: id,
            name: name,
            address: record[RemoteAccess.TXTKey.address].flatMap { $0.isEmpty ? nil : $0 },
            release: RemoteRelease.Statement(
                version: record[RemoteAccess.TXTKey.appVersion].flatMap { $0.isEmpty ? nil : $0 },
                line: record[RemoteAccess.TXTKey.releaseLine],
                floor: record[RemoteAccess.TXTKey.releaseFloor],
            ),
            endpoint: result.endpoint,
            viaRelay: false,
        )
    }
}

/// SPAKE2+ prover pairing over TLS-PSK (verifies host confirmation before sending ours).
private final class PairingLink {
    private static let requestTimeout: TimeInterval = 15

    private let queue = DispatchQueue(label: "wiki.qaq.ighostvt.cli.pairing")
    private let frames: RemoteFrameConnection
    private let channel = RemoteRequestChannel()

    private init(endpoint: NWEndpoint, hostID: String) {
        let parameters = RemoteTLS.parameters(
            keys: [RemoteTLS.Key(identity: RemoteAccess.pairingIdentity, secret: RemoteAccess.pairingKey)],
            serverName: hostID,
        )
        RemoteNetwork.keepOnLocalNetwork(parameters, to: endpoint)
        frames = RemoteFrameConnection(connection: NWConnection(to: endpoint, using: parameters), queue: queue)
        frames.onFrame = { [weak self] header, object in
            self?.channel.deliver(header, object)
        }
        frames.onClosed = { [weak self] _ in
            self?.channel.failAll()
        }
        queue.async { [frames] in frames.start() }
    }

    static func pair(
        with host: HostDiscovery.Host,
        code: String,
        deviceID: String,
        deviceName: String?,
    ) throws -> PairedRemoteHost {
        let link = PairingLink(endpoint: host.endpoint, hostID: host.id)
        defer { link.close() }
        let exchange: PairingExchange
        do {
            exchange = try PairingExchange(role: .prover, code: code)
        } catch {
            throw CLIError.pairingFailed("Unable to pair. Try again.")
        }

        let start = DaemonClient.message(.pairStart) { message in
            xpc_dictionary_set_string(message, iGhostVTWireKey.deviceID, deviceID)
            xpc_dictionary_set_string(
                message,
                iGhostVTWireKey.deviceName,
                RemoteAccess.sanitizedName(deviceName ?? ProcessInfo.processInfo.hostName),
            )
            RemoteRelease.state(in: message)
        }
        guard let share = try? exchange.makeShare() else { throw CLIError.pairingFailed("Unable to pair. Try again.") }
        DaemonClient.setData(share, iGhostVTWireKey.share, in: start)
        let answer = try link.request(start, hostName: host.name)
        guard let hostShare = DaemonClient.data(answer, iGhostVTWireKey.share),
              let hostConfirmation = DaemonClient.data(answer, iGhostVTWireKey.confirmation),
              let hostID = DaemonClient.string(answer, iGhostVTWireKey.hostID),
              let hostName = DaemonClient.string(answer, iGhostVTWireKey.hostName),
              // The host that answers has to be the one that was listed.
              hostID == host.id, hostID != AppFiles.ownHostID()
        else { throw CLIError.pairingFailed("Unable to pair. Try again.") }

        let sessionKey: SymmetricKey
        do {
            try exchange.receiveShare(hostShare)
            sessionKey = try exchange.verifyConfirmation(hostConfirmation)
        } catch {
            throw CLIError.pairingFailed("Incorrect code. Try again.")
        }
        let finish = DaemonClient.message(.pairFinish) { _ in }
        guard let confirmation = try? exchange.makeConfirmation() else {
            throw CLIError.pairingFailed("Unable to pair. Try again.")
        }
        DaemonClient.setData(confirmation, iGhostVTWireKey.confirmation, in: finish)
        _ = try link.request(finish, hostName: host.name)

        return PairedRemoteHost(
            id: hostID,
            name: RemoteAccess.sanitizedName(hostName),
            deviceID: deviceID,
            deviceKey: PairingExchange.deviceKey(sessionKey: sessionKey, hostID: hostID, deviceID: deviceID),
            pairedAt: Date(),
            // Through the relay the remote address is the relay's, not the host's.
            lastAddress: host.viaRelay ? nil : link.reachedAddress() ?? host.address,
            lastSeen: Date(),
        )
    }

    private func request(_ message: xpc_object_t, hostName: String) throws -> xpc_object_t {
        guard case let .reply(reply) = channel.send(message, on: queue, timeout: Self.requestTimeout, frames: { self.frames }) else {
            throw CLIError.hostUnreachable(hostName, [])
        }
        let code = iGhostVTReplyCode(rawValue: xpc_dictionary_get_int64(reply, iGhostVTWireKey.code))
        if code == .unsupportedVersion {
            throw CLIError.hostVersion(hostName, DaemonClient.string(reply, iGhostVTWireKey.appVersion) ?? "")
        }
        guard code == .success else {
            throw CLIError.pairingFailed(
                DaemonClient.string(reply, iGhostVTWireKey.errorMessage) ?? "Unable to pair. Try again.",
            )
        }
        return reply
    }

    private func reachedAddress() -> String? {
        queue.sync {
            guard case let .hostPort(host, _) = frames.connection.currentPath?.remoteEndpoint else { return nil }
            return RemoteNetwork.ipv4Description(host)
        }
    }

    private func close() {
        queue.sync {
            frames.onClosed = nil
            frames.close(reason: "pairing over")
            channel.failAll()
        }
    }
}
