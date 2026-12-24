import CryptoKit
import Darwin
import Dispatch
import Foundation
import Network

// The relay end to end: a real `ighostvt-relay` (the Go server under
// `Relay/`), the helper's own `RelayLink` registering a stand-in host, and
// clients reaching that host through the relay with remote-access TLS and an
// SNI — the same parameters the app uses. Loopback only.
//
//   relay-harness <ighostvt-relay binary> [--stress]
//       spawns the relay itself, so it can also kill and restart it
//   RELAY_CONFIG=<file.vtrpsc> relay-harness --external [--stress]
//       an already running relay (a container, a link with netem on it);
//       RELAY_RESTART_COMMAND, when set, is how to restart it
//
// --stress adds the long runs: bulk throughput, parallel streams, churn,
// a reader that falls behind, small writes and how long they take, clients
// that vanish mid-transfer, and a relay that dies under load.

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

var failures = 0

func check(_ condition: Bool, _ description: String) {
    if condition {
        print("  ok   \(description)")
    } else {
        failures += 1
        print("  FAIL \(description)")
    }
}

func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return true
        }
        Thread.sleep(forTimeInterval: 0.02)
    }
    return condition()
}

let arguments = Array(CommandLine.arguments.dropFirst())
let isStress = arguments.contains("--stress")
let isExternal = arguments.contains("--external")
/// A slow link (netem) stretches every deadline, and shrinks the stress
/// runs' volumes by `RELAY_STRESS_SCALE`.
let slowFactor = Double(ProcessInfo.processInfo.environment["RELAY_SLOW_FACTOR"] ?? "") ?? 1
let stressScale = Double(ProcessInfo.processInfo.environment["RELAY_STRESS_SCALE"] ?? "") ?? 1

func scaled(_ byteCount: Int) -> Int {
    max(64 * 1024, Int(Double(byteCount) * stressScale))
}

func mebibytes(_ byteCount: Int) -> String {
    String(format: "%.1f MiB", Double(byteCount) / 1_048_576)
}

// MARK: - The relay

final class RelayProcess {
    let binary: String
    let dataDirectory: String
    let port: UInt16
    private(set) var process: Process?

    init(binary: String) {
        self.binary = binary
        dataDirectory = NSTemporaryDirectory() + "relay-harness-\(getpid())"
        try? FileManager.default.removeItem(atPath: dataDirectory)
        try? FileManager.default.createDirectory(atPath: dataDirectory, withIntermediateDirectories: true)
        port = ListenerPort.free().rawValue
    }

    var environment: [String: String] {
        [
            "RELAY_DATA": dataDirectory,
            "RELAY_LISTEN": "127.0.0.1:\(port)",
            "RELAY_PUBLIC_HOST": "127.0.0.1",
            "RELAY_PUBLIC_PORT": "\(port)",
            "RELAY_NAME": "Harness Relay",
            // Every client here comes from 127.0.0.1; the limit has unit
            // tests of its own.
            "RELAY_RATE_PER_IP": "0",
            "PATH": "/usr/bin:/bin",
        ]
    }

    func start() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["serve"]
        process.environment = environment
        let log = FileHandle(forWritingAtPath: logPath) ?? {
            FileManager.default.createFile(atPath: logPath, contents: nil)
            return FileHandle(forWritingAtPath: logPath)!
        }()
        log.seekToEndOfFile()
        process.standardOutput = log
        process.standardError = log
        try! process.run()
        self.process = process
    }

    var logPath: String {
        dataDirectory + "/relay.log"
    }

    func kill() {
        guard let process else { return }
        Darwin.kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
        self.process = nil
    }

    func stop() {
        guard let process else { return }
        process.terminate()
        process.waitUntilExit()
        self.process = nil
    }

    var configuration: Data? {
        FileManager.default.contents(atPath: dataDirectory + "/ighostvt.vtrpsc")
    }

    /// Resident memory in KiB.
    var residentKiB: Int? {
        guard let pid = process?.processIdentifier else { return nil }
        return Int(run("/bin/ps", ["-o", "rss=", "-p", "\(pid)"]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func status() -> String {
        run(binary, ["status"], environment: environment)
    }

    private func run(_ path: String, _ arguments: [String], environment: [String: String]? = nil) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try? process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

var relayProcess: RelayProcess?
let configuration: RelayConfiguration
if isExternal {
    guard let path = ProcessInfo.processInfo.environment["RELAY_CONFIG"],
          let data = FileManager.default.contents(atPath: path),
          let parsed = try? RelayConfiguration(data: data)
    else {
        print("RELAY_CONFIG must name a readable .vtrpsc")
        exit(2)
    }
    configuration = parsed
    print("relay (external) at \(configuration.endpointDescription)")
} else {
    guard let binary = arguments.first(where: { !$0.hasPrefix("--") }) else {
        print("usage: relay-harness <ighostvt-relay> [--stress]")
        exit(2)
    }
    let relay = RelayProcess(binary: binary)
    relay.start()
    relayProcess = relay
    print("relay (spawned) on 127.0.0.1:\(relay.port)")
    check(waitUntil(10) { relay.configuration != nil }, "the relay writes its configuration")
    guard let data = relay.configuration, let parsed = try? RelayConfiguration(data: data) else {
        print("no usable configuration; relay log:")
        print((try? String(contentsOfFile: relay.logPath, encoding: .utf8)) ?? "")
        exit(1)
    }
    configuration = parsed
    check(configuration.host == "127.0.0.1" && configuration.port == relay.port, "with the endpoint it was given")
    check(
        !((try? String(contentsOfFile: relay.logPath, encoding: .utf8)) ?? "")
            .contains(configuration.key.base64EncodedString()),
        "and never logs the private key",
    )
}

// The host's ping to the relay, short enough for a run to see it work.
RelayLink.pingInterval = 3
RelayLink.pongTimeout = 3 * slowFactor

/// Every line the host side logs.
final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.withLock { lines.append(line) }
    }

    func contains(_ text: String) -> Bool {
        lock.withLock { lines.contains { $0.localizedCaseInsensitiveContains(text) } }
    }
}

let remoteLog = LogLines()
RemoteLog.sink = { remoteLog.append($0) }

/// Registered as far as the relay is concerned, not only as the link
/// believes: a link held open by a proxy can believe it long after the
/// relay forgot it.
func isListed(_ hostID: String) -> Bool {
    if case let .success(hosts) = listHosts() {
        return hosts.contains { $0.id == hostID }
    }
    return false
}

func restartRelay() -> Bool {
    if let relayProcess {
        relayProcess.kill()
        relayProcess.start()
        return true
    }
    if let command = ProcessInfo.processInfo.environment["RELAY_RESTART_COMMAND"] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        try? process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
    return false
}

// MARK: - A host behind the relay

let deviceKey = Data(SHA256.hash(data: Data("relay-harness-device".utf8)))
let deviceID = "HARNESS-DEVICE"

/// What `RemoteService` is to `RelayLink`: a TLS-PSK listener on loopback
/// (the relay listener), here echoing every byte back.
final class FakeHost: RelayLinkHost {
    let queue = DispatchQueue(label: "relay-harness.host")
    let relayHostID: String
    var hostName = "Harness Host"
    private(set) var relayListenerPort: UInt16?
    private(set) var arrivals: [String?] = []
    private(set) var accepted = 0
    private(set) var open = 0
    private(set) var exporters: [Data] = []
    /// Microseconds to wait before each read: a reader that falls behind.
    var readDelay: UInt32 = 0
    /// Off: what arrives is only noted in `heard`, as by a host whose
    /// program does not echo it (a password prompt).
    var echoes = true
    /// Each read while not echoing: when, and the bytes heard so far.
    private(set) var heard: [(at: Date, total: Int)] = []
    /// Admits connections the way `RemoteService.accept` does: at most
    /// `RemoteAccess.maximumUnauthenticatedConnections` between the accept
    /// and the device's first bytes (its hello), the rest waiting their
    /// turn, up to `RemoteAccess.maximumWaitingConnections` of them.
    let gatesHandshakes: Bool
    private var handshaking: Set<ObjectIdentifier> = []
    private var waitingToHandshake: [NWConnection] = []
    private(set) var mostHandshaking = 0
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private(set) var states: [ObjectIdentifier: String] = [:]

    var openStates: [String] {
        connections.keys.map { states[$0] ?? "?" }
    }

    init(hostID: String = UUID().uuidString, gatesHandshakes: Bool = false) {
        relayHostID = hostID
        self.gatesHandshakes = gatesHandshakes
        let listener = try! NWListener(using: {
            let parameters = RemoteTLS.parameters(keys: [
                RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey)
            ])
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: ListenerPort.free())
            return parameters
        }())
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            if case .ready = state {
                self?.relayListenerPort = listener?.port?.rawValue
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.admit(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
        _ = waitUntil { self.queue.sync { self.relayListenerPort != nil } }
    }

    func noteRelayArrival(from address: String?) {
        arrivals.append(address)
    }

    private func admit(_ connection: NWConnection) {
        guard gatesHandshakes, handshaking.count >= RemoteAccess.maximumUnauthenticatedConnections else {
            return serve(connection)
        }
        guard waitingToHandshake.count < RemoteAccess.maximumWaitingConnections else {
            return connection.cancel()
        }
        waitingToHandshake.append(connection)
    }

    private func handshakeEnded(_ id: ObjectIdentifier) {
        guard handshaking.remove(id) != nil else { return }
        while handshaking.count < RemoteAccess.maximumUnauthenticatedConnections, !waitingToHandshake.isEmpty {
            serve(waitingToHandshake.removeFirst())
        }
    }

    private func serve(_ connection: NWConnection) {
        accepted += 1
        open += 1
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        if gatesHandshakes {
            handshaking.insert(id)
            mostHandshaking = max(mostHandshaking, handshaking.count)
        }
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            states[id] = "\(state)"
            switch state {
            case .ready:
                if let secret = RemoteTLS.exporterSecret(of: connection) {
                    exporters.append(secret)
                }
                echo(connection)
            case .failed, .cancelled:
                if connections.removeValue(forKey: id) != nil {
                    open -= 1
                }
                handshakeEnded(id)
                connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func echo(_ connection: NWConnection) {
        let delay = readDelay
        states[ObjectIdentifier(connection)] = "reading"
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            let next = { [weak self] in
                if isComplete || error != nil {
                    connection.cancel()
                    return
                }
                if delay > 0 {
                    self?.queue.asyncAfter(deadline: .now() + .microseconds(Int(delay))) { self?.echo(connection) }
                } else {
                    self?.echo(connection)
                }
            }
            if let data, !data.isEmpty {
                handshakeEnded(ObjectIdentifier(connection))
            }
            if let data, !data.isEmpty, !echoes {
                heard.append((Date(), (heard.last?.total ?? 0) + data.count))
                next()
            } else if let data, !data.isEmpty {
                states[ObjectIdentifier(connection)] = "writing \(data.count)"
                connection.send(content: data, completion: .contentProcessed { _ in next() })
            } else {
                next()
            }
        }
    }

    func stop() {
        listener?.cancel()
        for connection in connections.values {
            connection.cancel()
        }
    }
}

func makeLink(_ host: FakeHost, key: Data, configuration: RelayConfiguration = configuration) -> RelayLink {
    host.queue.sync {
        let link = try! RelayLink(service: host, configuration: configuration, hostKey: key)
        link.start()
        return link
    }
}

func state(of link: RelayLink, on host: FakeHost) -> RelayState {
    host.queue.sync { link.state }
}

// Built with `-D LEGACY_HOST` against a 1.6 tag's `RelayLink.swift`, to
// run a 1.6 host against this relay: it parks nothing.
#if LEGACY_HOST
    let isLegacyHost = true
#else
    let isLegacyHost = false
#endif

/// The legs `link` has dialling or parked, and the app connections that
/// came through one.
func legs(of link: RelayLink, on host: FakeHost) -> (parked: Int, joined: Int) {
    #if LEGACY_HOST
        (0, 0)
    #else
        host.queue.sync { (link.parkedLegCount, link.joinedLegCount) }
    #endif
}

/// Low Power Mode as `link` hears of it; a 1.6 host never does.
func setLowPowerMode(_ isEnabled: Bool, of link: RelayLink, on host: FakeHost) {
    #if !LEGACY_HOST
        host.queue.sync { link.lowPowerModeChanged(isEnabled) }
    #endif
}

/// Every host's legs the relay holds, when its status can be asked.
func relayParkedLegs() -> Int? {
    guard let relayProcess else { return nil }
    let line = relayProcess.status().split(separator: "\n").first { $0.hasPrefix("parked ") }
    return line?.split(separator: " ").dropFirst().first.flatMap { Int($0) }
}

// MARK: - Clients

final class Client {
    let connection: NWConnection
    let queue = DispatchQueue(label: "relay-harness.client")
    private(set) var isReady = false
    private(set) var failure: String?
    /// With `sendsHello`, when the byte it sent on being ready came back:
    /// what a tab waits for, its hello answered.
    private(set) var answeredAt: Date?

    init(
        hostID: String,
        key: Data = deviceKey,
        endpoint: NWEndpoint = configuration.endpoint,
        sendsHello: Bool = false
    ) {
        let parameters = RemoteTLS.parameters(
            keys: [RemoteTLS.Key(identity: Data(deviceID.utf8), secret: key)],
            serverName: hostID,
        )
        connection = NWConnection(to: endpoint, using: parameters)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.isReady = true
                if sendsHello {
                    self?.hello()
                }
            case let .failed(error): self?.failure = "\(error)"
            case let .waiting(error): self?.failure = "\(error)"
            case .cancelled: self?.failure = self?.failure ?? "cancelled"
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func hello() {
        connection.send(content: Data([1]), completion: .idempotent)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] data, _, _, _ in
            if data?.isEmpty == false {
                self?.answeredAt = Date()
            }
        }
    }

    /// Ready, or nil once it failed or `timeout` passed.
    func waitReady(_ timeout: TimeInterval = 15) -> Bool {
        _ = waitUntil(timeout * slowFactor) { queue.sync { isReady || failure != nil } }
        return queue.sync { isReady }
    }

    /// Sends `byteCount` pseudo-random bytes as fast as the link takes them
    /// while reading the echo; true when every byte came back, in order.
    func roundTrip(_ byteCount: Int, timeout: TimeInterval = 120) -> (ok: Bool, seconds: Double) {
        let start = Date()
        var generator = SystemRandomNumberGenerator()
        let chunk = Data((0 ..< 64 * 1024).map { _ in UInt8.random(in: 0 ... 255, using: &generator) })
        var sentHash = SHA256()
        var receivedHash = SHA256()
        var sent = 0
        var received = 0
        var broken = false
        let done = DispatchSemaphore(value: 0)
        func send() {
            guard sent < byteCount, !broken else { return }
            let piece = chunk.prefix(min(chunk.count, byteCount - sent))
            sent += piece.count
            sentHash.update(data: piece)
            connection.send(content: piece, completion: .contentProcessed { error in
                if error != nil {
                    broken = true
                    done.signal()
                } else {
                    send()
                }
            })
        }
        func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, isComplete, error in
                if let data {
                    received += data.count
                    receivedHash.update(data: data)
                }
                if received >= byteCount || isComplete || error != nil {
                    if received < byteCount {
                        broken = true
                    }
                    done.signal()
                } else {
                    receive()
                }
            }
        }
        queue.async {
            send()
            receive()
        }
        let finished = done.wait(timeout: .now() + timeout * slowFactor) == .success
        return queue.sync {
            let ok = finished && !broken && received == byteCount
                && Data(sentHash.finalize()) == Data(receivedHash.finalize())
            return (ok, Date().timeIntervalSince(start))
        }
    }

    var exporter: Data? {
        queue.sync { RemoteTLS.exporterSecret(of: connection) }
    }

    func close() {
        connection.cancel()
    }
}

func listHosts(_ configuration: RelayConfiguration = configuration) -> Result<[RelayHostEntry], RelayError> {
    let semaphore = DispatchSemaphore(value: 0)
    let box = ResultBox()
    RelayControl.listHosts(configuration: configuration, timeout: 6 * slowFactor) { result in
        box.result = result
        semaphore.signal()
    }
    semaphore.wait()
    return box.result!
}

final class ResultBox: @unchecked Sendable {
    var result: Result<[RelayHostEntry], RelayError>?
}

/// A control connection by hand, for what the client library would never
/// send.
func rawControl(version: UInt8) -> [[String: Any]] {
    let queue = DispatchQueue(label: "relay-harness.raw")
    let connection = NWConnection(to: configuration.endpoint, using: .tcp)
    var frames: [[String: Any]] = []
    var buffer = Data()
    var finished = false
    connection.stateUpdateHandler = { state in
        if case .ready = state {
            connection.send(content: Data(RelayControl.magic + [version]), completion: .idempotent)
        }
    }
    func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if let data {
                buffer.append(data)
                while buffer.count >= 4 {
                    let length = Int(buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) })
                    guard buffer.count >= 4 + length else { break }
                    if let object = try? JSONSerialization.jsonObject(with: buffer.subdata(in: 4 ..< 4 + length)) as? [String: Any] {
                        frames.append(object)
                    }
                    buffer.removeSubrange(0 ..< 4 + length)
                }
            }
            if isComplete || error != nil {
                finished = true
            } else {
                read()
            }
        }
    }
    connection.start(queue: queue)
    queue.async { read() }
    _ = waitUntil(6 * slowFactor) { queue.sync { finished } }
    connection.cancel()
    return queue.sync { frames }
}

final class ResultsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool]
    init(count: Int) {
        values = Array(repeating: false, count: count)
    }

    func set(_ index: Int, _ value: Bool) {
        lock.withLock { values[index] = value }
    }

    var all: Bool {
        lock.withLock { values.allSatisfy { $0 } }
    }

    var any: Bool {
        lock.withLock { values.contains(true) }
    }
}

/// The relay's resident memory, sampled every 100 ms.
final class MemorySampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Int?
    private var isRunning = false

    func start() {
        guard let relayProcess else { return }
        isRunning = true
        DispatchQueue.global().async { [self] in
            while lock.withLock({ isRunning }) {
                if let value = relayProcess.residentKiB {
                    lock.withLock { peak = max(peak ?? 0, value) }
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
    }

    func stop() {
        lock.withLock { isRunning = false }
    }

    var peakKiB: Int? {
        lock.withLock { peak }
    }
}

/// Nearest rank: the value `fraction` of `sorted` are at or below.
func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
    sorted[max(0, min(sorted.count - 1, Int((Double(sorted.count) * fraction).rounded(.up)) - 1))]
}

/// `count` clients opened at once through `link`, each saying hello the
/// moment it is ready, as restored tabs do: milliseconds until each hello
/// was answered, sorted, or nil when one never was.
func burst(_ count: Int, to host: FakeHost, through link: DelayProxy) -> [Double]? {
    let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: link.port)!)
    let start = Date()
    let clients = (0 ..< count).map { _ in Client(hostID: host.relayHostID, endpoint: endpoint, sendsHello: true) }
    defer { clients.forEach { $0.close() } }
    let answered = clients.map { client in
        _ = waitUntil(20 * slowFactor) { client.queue.sync { client.answeredAt != nil || client.failure != nil } }
        return client.queue.sync { client.answeredAt }
    }
    guard answered.allSatisfy({ $0 != nil }) else { return nil }
    return answered.map { $0!.timeIntervalSince(start) * 1000 }.sorted()
}

/// `count` writes of `size` bytes, `together` of them back to back then a
/// pause of `gap`, at a host that does not echo: milliseconds until the
/// last byte of each arrived, sorted.
func writeDelays(
    _ client: Client,
    host: FakeHost,
    count: Int,
    size: Int,
    together: Int,
    gap: TimeInterval
) -> [Double]? {
    let heardBefore = host.queue.sync { host.heard.last?.total ?? 0 }
    var sent: [Date] = []
    for _ in 0 ..< count {
        sent.append(Date())
        client.connection.send(content: Data(count: size), completion: .idempotent)
        if sent.count % together == 0 {
            Thread.sleep(forTimeInterval: gap)
        }
    }
    let expected = heardBefore + count * size
    guard waitUntil(10, { host.queue.sync { host.heard.last?.total ?? 0 } >= expected }) else { return nil }
    let heard = host.queue.sync { host.heard }
    // Each write's last byte came with the first read that took the count past it.
    let arrived = (1 ... count).map { index in heard.first { $0.total >= heardBefore + index * size }!.at }
    return zip(sent, arrived).map { $1.timeIntervalSince($0) * 1000 }.sorted()
}

// MARK: - Behaviour

print("configuration")
check(
    configuration.fingerprint == (try? RelayConfiguration(data: configuration.encoded()))?.fingerprint,
    "a configuration survives being written back"
)
check((try? RelayConfiguration(data: Data("{}".utf8))) == nil, "a file that is not one is refused")
var otherVersion = (try! JSONSerialization.jsonObject(with: configuration.encoded()) as! [String: Any])
otherVersion["version"] = 2
check(
    (try? RelayConfiguration(data: JSONSerialization.data(withJSONObject: otherVersion))) == nil,
    "a file format this build does not know is refused",
)

print("registration")
let hostKey = P256.Signing.PrivateKey().rawRepresentation
let host = FakeHost()
if case let .success(hosts) = listHosts() {
    check(!hosts.contains { $0.id == host.relayHostID }, "a host is not listed before it registers")
} else {
    check(false, "the relay answers a signed list")
}
var link = makeLink(host, key: hostKey)
check(waitUntil(10 * slowFactor) { state(of: link, on: host) == .registered }, "the host registers")
if case let .success(hosts) = listHosts() {
    let entry = hosts.first { $0.id == host.relayHostID }
    check(entry?.name == "Harness Host", "and is listed under its name")
    check(entry?.appVersion == RemoteAccess.wireVersion, "with the version it runs")
} else {
    check(false, "the relay lists the host")
}
var wrongKey = configuration
wrongKey.key = P256.Signing.PrivateKey().rawRepresentation
if case let .failure(error) = listHosts(wrongKey) {
    check(error == .refused("auth"), "a list signed with another key is refused (\(error))")
} else {
    check(false, "a list signed with another key is refused")
}
let refusal = rawControl(version: UInt8(RelayControl.protocolVersion + 1))
check(
    refusal.first?["version"] as? Int == RelayControl.protocolVersion
        && refusal.last?["reason"] as? String == "version",
    "another protocol version gets the relay's hello and a version refusal",
)
/// A 1.6 relay's hello offers no parking.
let relayOffersParking = (refusal.first?["parkLegs"] as? Int ?? 0) > 0
print("  (this relay \(relayOffersParking ? "takes" : "offers no") parked legs)")

print("data path")
let client = Client(hostID: host.relayHostID)
check(client.waitReady(), "a client reaches the host through the relay by SNI")
check(
    client.exporter != nil && host.queue.sync { host.exporters.contains(client.exporter!) },
    "end-to-end TLS: both ends read the same exporter secret"
)
check(client.roundTrip(1 << 20).ok, "a mebibyte goes there and back intact")
check(
    host.queue.sync { host.arrivals.last.flatMap { $0 }?.isEmpty == false },
    "the host learns where the connection came from"
)
client.close()

let upperCased = Client(hostID: host.relayHostID.uppercased())
check(upperCased.waitReady(), "the host id matches whatever its case")
upperCased.close()

let wrongDevice = Client(hostID: host.relayHostID, key: Data(count: 32))
check(!wrongDevice.waitReady(), "a key the host does not hold fails the handshake through the relay too")
let nobody = Client(hostID: UUID().uuidString)
let nobodyStart = Date()
check(!nobody.waitReady(), "an unregistered host id goes nowhere")
check(Date().timeIntervalSince(nobodyStart) < 5 * slowFactor, "and says so at once, not after a timeout")

#if !LEGACY_HOST
    checkSpliceEnds()
#endif

print("parked legs")
if isLegacyHost {
    print("  skip (a 1.6 host parks none)")
} else if relayOffersParking {
    let parkedBoth = waitUntil(10 * slowFactor) { legs(of: link, on: host).parked == 2 && relayParkedLegs() ?? 2 == 2 }
    check(parkedBoth, "the host keeps two legs parked at the relay")
    let joinedBefore = legs(of: link, on: host).joined
    let parkedClient = Client(hostID: host.relayHostID)
    check(
        parkedClient.waitReady() && parkedClient.roundTrip(1 << 20).ok,
        "a client joined to one gets through, a mebibyte there and back"
    )
    check(legs(of: link, on: host).joined == joinedBefore + 1, "with no call back")
    check(
        host.queue.sync { host.arrivals.last.flatMap { $0 }?.isEmpty == false },
        "and the host learns where it came from"
    )
    parkedClient.close()
    check(
        waitUntil(10 * slowFactor) { legs(of: link, on: host).parked == 2 && relayParkedLegs() ?? 2 == 2 },
        "the host parks another in its place",
    )

    // Low Power Mode, like a metered or Low Data path, is no place for
    // legs that cost keepalives and a dial every few minutes.
    setLowPowerMode(true, of: link, on: host)
    check(
        waitUntil(10 * slowFactor) { legs(of: link, on: host).parked == 0 && relayParkedLegs() ?? 0 == 0 },
        "in Low Power Mode the host lets its parked legs go",
    )
    let joinedInLowPower = legs(of: link, on: host).joined
    let lowPowerClient = Client(hostID: host.relayHostID)
    check(lowPowerClient.waitReady() && lowPowerClient.roundTrip(64 * 1024).ok, "and clients come by call back")
    check(legs(of: link, on: host).joined == joinedInLowPower, "joined to no leg")
    lowPowerClient.close()
    setLowPowerMode(false, of: link, on: host)
    check(
        waitUntil(10 * slowFactor) { legs(of: link, on: host).parked == 2 && relayParkedLegs() ?? 2 == 2 },
        "and parks them again once it is off",
    )
} else {
    Thread.sleep(forTimeInterval: 1)
    check(legs(of: link, on: host).parked == 0, "a relay that offers no parking is never asked to park")
    let fallback = Client(hostID: host.relayHostID)
    check(fallback.waitReady() && fallback.roundTrip(64 * 1024).ok, "and clients get through by call back")
    fallback.close()
}
check(!remoteLog.contains("park"), "nothing about parking is logged")

print("parked legs the host loses first")
// Each end's keepalive runs on its own clock, so the host can see a leg die
// before the relay does. The leg it parks in its place then finds the relay
// still counting the dead one, and is refused as `full` until the relay
// notices too: parking has to come back after that, not stay off.
if isExternal || isLegacyHost || !relayOffersParking {
    print("  skip (\(isExternal ? "this relay's status cannot be asked" : "nothing is parked here"))")
} else {
    let otherLegs = relayParkedLegs() ?? 0
    let strandingLink = StrandingProxy(to: configuration.endpoint)
    var strandingConfiguration = configuration
    strandingConfiguration.port = strandingLink.port
    let strandedHost = FakeHost()
    let strandedLink = makeLink(
        strandedHost,
        key: P256.Signing.PrivateKey().rawRepresentation,
        configuration: strandingConfiguration
    )
    check(
        waitUntil(10 * slowFactor) {
            legs(of: strandedLink, on: strandedHost).parked == 2 && relayParkedLegs() == otherLegs + 2
        },
        "a host parks two legs",
    )
    strandingLink.strand(keeping: 1) // its control connection came first
    Thread.sleep(forTimeInterval: 2.5)
    check(relayParkedLegs() == otherLegs + 2, "they die on its side only, and the relay holds on to them")
    strandingLink.releaseStranded()
    check(
        waitUntil(20 * slowFactor) {
            legs(of: strandedLink, on: strandedHost).parked == 2 && relayParkedLegs() == otherLegs + 2
        },
        "once the relay lets them go the host parks two again",
    )
    check(!remoteLog.contains("park"), "and says nothing about the refusals on the way")
    let afterStranding = Client(hostID: strandedHost.relayHostID)
    check(afterStranding.waitReady() && afterStranding.roundTrip(64 * 1024).ok, "a client then gets through")
    afterStranding.close()
    strandedHost.queue.sync { strandedLink.stop() }
    strandedHost.stop()
    strandingLink.stop()
}

print("bursts")
let burst = (0 ..< 20).map { _ in Client(hostID: host.relayHostID) }
check(
    burst.map { $0.waitReady(20 * slowFactor) }.allSatisfy { $0 },
    "twenty clients at once all get through (call backs past sixteen wait their turn)"
)
burst.forEach { $0.close() }

// Loopback hides Nagle (macOS acknowledges at once), so no timing here
// would catch it coming back on the splice's hop into the relay listener;
// its parameters can.
#if !LEGACY_HOST
    let loopbackTCP = RelaySplice.loopbackParameters().defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options
    check(loopbackTCP?.noDelay == true, "the splice into the relay listener sends small writes at once, without Nagle")
#endif

print("bursts over a slow link")
// Tabs restored together, 75 ms between the app and the relay and 75 ms
// between the relay and the host (150 ms end to end), the host admitting
// handshakes as `RemoteService` does: the wait is in its call backs and
// in its handshakes, and only as many of either run at once as it allows.
if isExternal {
    print("  skip (this relay's link has latency of its own)")
} else {
    let slowLink = DelayProxy(to: configuration.endpoint, oneWay: 0.0375)
    var slowConfiguration = configuration
    slowConfiguration.host = "127.0.0.1"
    slowConfiguration.port = slowLink.port
    let slowHost = FakeHost(gatesHandshakes: true)
    let slowHostLink = makeLink(
        slowHost,
        key: P256.Signing.PrivateKey().rawRepresentation,
        configuration: slowConfiguration
    )
    check(
        waitUntil(10 * slowFactor) { state(of: slowHostLink, on: slowHost) == .registered },
        "a host registers over it"
    )
    let roundTrip = 4 * slowLink.oneWay * 1000
    for count in [1, 10, 16, 20] {
        guard let times = burst(count, to: slowHost, through: slowLink) else {
            check(false, "\(count) clients at once all get through")
            continue
        }
        print(String(
            format: "    %2d at once: hello answered after %4.0f ms (first), %4.0f (median), %4.0f (last)",
            count,
            times.first!,
            percentile(times, 0.5),
            times.last!,
        ))
        if count == 16, !isLegacyHost {
            // In waves of four the last is answered about a second after
            // the first; together, they differ only by the round trip the
            // TLS session cache saves the one that resumes a session, and
            // the two the host's parked legs save the first two.
            let spread = times.last! - times.first!
            check(
                spread < 3 * roundTrip * slowFactor,
                "sixteen at once are served together, not in waves (\(Int(spread)) ms from first to last)"
            )
        }
        _ = waitUntil(10) { slowHost.queue.sync { slowHost.open } == 0 }
    }
    print("    at most \(slowHost.queue.sync { slowHost.mostHandshaking }) handshaking at once")
    slowHost.queue.sync { slowHostLink.stop() }
    slowHost.stop()
    slowLink.stop()
}

print("cold connect over slow links")
// One tab at a time, as a person opens one, the app and the host each on a
// link of its own: TCP and TLS to the host through the relay, then the
// hello and its answer.
if isExternal {
    print("  skip (this relay's link has latency of its own)")
} else {
    for (appOneWay, hostOneWay) in [(0.0375, 0.0375), (0.075, 0.075)] {
        let appLink = DelayProxy(to: configuration.endpoint, oneWay: appOneWay)
        let hostLink = DelayProxy(to: configuration.endpoint, oneWay: hostOneWay)
        var hostConfiguration = configuration
        hostConfiguration.port = hostLink.port
        let coldHost = FakeHost()
        let coldLink = makeLink(
            coldHost,
            key: P256.Signing.PrivateKey().rawRepresentation,
            configuration: hostConfiguration
        )
        let label = "\(Int(appOneWay * 2000)) ms app–relay, \(Int(hostOneWay * 2000)) ms relay–host round trips"
        check(
            waitUntil(10 * slowFactor) { state(of: coldLink, on: coldHost) == .registered },
            "a host registers (\(label))"
        )
        Thread.sleep(forTimeInterval: 1)
        let joinedBefore = legs(of: coldLink, on: coldHost).joined
        var times: [Double] = []
        for _ in 0 ..< 10 {
            guard let time = burst(1, to: coldHost, through: appLink)?.first else { break }
            times.append(time)
            _ = waitUntil(10) { coldHost.queue.sync { coldHost.open } == 0 }
            Thread.sleep(forTimeInterval: 1)
        }
        check(times.count == 10, "ten clients one after another all get through")
        let joined = legs(of: coldLink, on: coldHost).joined - joinedBefore
        if relayOffersParking, !isLegacyHost {
            check(joined == times.count, "each joined to a parked leg (\(joined) of \(times.count))")
        }
        if !times.isEmpty {
            let sorted = times.sorted()
            print(String(
                format: "    %@: hello answered after %4.0f ms (median), %4.0f (fastest), %4.0f (slowest); %d of %d joined to a parked leg",
                label,
                percentile(sorted, 0.5),
                sorted.first!,
                sorted.last!,
                joined,
                times.count,
            ))
        }
        coldHost.queue.sync { coldLink.stop() }
        coldHost.stop()
        appLink.stop()
        hostLink.stop()
    }
}

print("identity")
let impostorHost = FakeHost(hostID: host.relayHostID)
let impostor = makeLink(impostorHost, key: P256.Signing.PrivateKey().rawRepresentation)
check(
    waitUntil(10 * slowFactor) { state(of: impostor, on: impostorHost) == .conflict },
    "another key cannot register a host id that is taken"
)
check(state(of: link, on: host) == .registered, "and the real host stays registered")
impostorHost.queue.sync { impostor.stop() }
impostorHost.stop()

let copyHost = FakeHost(hostID: host.relayHostID)
let copy = makeLink(copyHost, key: hostKey)
check(
    waitUntil(10 * slowFactor) { state(of: copy, on: copyHost) == .registered },
    "the same key registering again takes over"
)
check(
    waitUntil(10 * slowFactor) { state(of: link, on: host) == .conflict },
    "the one it replaced is told and stops retrying"
)
Thread.sleep(forTimeInterval: 3)
check(state(of: copy, on: copyHost) == .registered, "and the two do not trade places")
copyHost.queue.sync { copy.stop() }
copyHost.stop()
host.queue.sync { link.stop() }
link = makeLink(host, key: hostKey)
check(waitUntil(10 * slowFactor) { state(of: link, on: host) == .registered }, "a fresh link registers again")

print("relay restart")
if restartRelay() {
    // Through a published container port the Mac side of the control
    // connection belongs to a proxy that may outlive the relay; only a
    // spawned relay's death is seen at once.
    if !isExternal {
        check(waitUntil(5) { state(of: link, on: host) != .registered }, "the host notices the relay went away")
    }
    check(waitUntil(20 * slowFactor) { isListed(host.relayHostID) }, "and registers again once it is back")
    let after = Client(hostID: host.relayHostID)
    check(after.waitReady(), "clients get through again")
    check(after.roundTrip(256 * 1024).ok, "and their data does")
    after.close()
} else {
    print("  skip (no way to restart this relay)")
}

// MARK: - Stress

func relayMemory() -> String {
    relayProcess?.residentKiB.map { "\($0 / 1024) MiB" } ?? "n/a"
}

/// RELAY_STRESS_ONLY=dies,churn runs only those parts.
func wants(_ part: String) -> Bool {
    guard let only = ProcessInfo.processInfo.environment["RELAY_STRESS_ONLY"] else { return true }
    return only.split(separator: ",").contains(Substring(part))
}

if isStress {
  if wants("bulk") {
    print("stress: bulk")
    let bulk = Client(hostID: host.relayHostID)
    if bulk.waitReady() {
        let size = scaled(256 << 20)
        let (ok, seconds) = bulk.roundTrip(size, timeout: 1200)
        check(
            ok,
            "\(mebibytes(size)) there and back intact, "
                + String(format: "%.1f MiB/s each way", Double(size) / 1_048_576 / seconds)
        )
    } else {
        check(false, "a bulk client connects")
    }
    bulk.close()
    print("    relay resident memory: \(relayMemory())")

  }
  if wants("parallel") {
    print("stress: parallel")
    let parallel = (0 ..< 8).map { _ in Client(hostID: host.relayHostID) }
    check(parallel.map { $0.waitReady(20) }.allSatisfy { $0 }, "eight streams connect")
    let group = DispatchGroup()
    let results = ResultsBox(count: parallel.count)
    let parallelStart = Date()
    for (index, client) in parallel.enumerated() {
        DispatchQueue.global().async(group: group) {
            results.set(index, client.roundTrip(scaled(32 << 20), timeout: 1200).ok)
        }
    }
    group.wait()
    let elapsed = Date().timeIntervalSince(parallelStart)
    check(
        results.all,
        "8 × \(mebibytes(scaled(32 << 20))) in parallel intact, "
            + String(format: "%.1f MiB/s in all", Double(8 * scaled(32 << 20)) / 1_048_576 / elapsed)
    )
    parallel.forEach { $0.close() }
    print("    relay resident memory: \(relayMemory())")

  }
  if wants("churn") {
    print("stress: churn")
    let churnStart = Date()
    var churned = 0
    let churnCount = stressScale < 1 ? max(30, Int(300 * stressScale)) : 300
    for _ in 0 ..< churnCount {
        let client = Client(hostID: host.relayHostID)
        if client.waitReady(), client.roundTrip(4096, timeout: 10).ok {
            churned += 1
        }
        client.close()
    }
    check(
        churned == churnCount,
        "\(churnCount) connections opened, used and closed one after another (\(churned) ok, \(Int(Date().timeIntervalSince(churnStart))) s)"
    )
    check(
        waitUntil(30) { host.queue.sync { host.open } == 0 },
        "every one of them is gone from the host afterwards (\(host.queue.sync { host.open }) open)"
    )
    if let relayProcess {
        check(waitUntil(30) { relayProcess.status().contains("splices    0 active") }, "and from the relay")
    }
    print("    relay resident memory: \(relayMemory())")

  }
  if wants("backlog") {
    print("stress: a reader that falls behind")
    host.queue.sync { host.readDelay = 20000 }
    let flood = Client(hostID: host.relayHostID)
    if flood.waitReady() {
        let sampler = MemorySampler()
        sampler.start()
        let (ok, seconds) = flood.roundTrip(scaled(16 << 20), timeout: 1200)
        sampler.stop()
        check(
            ok,
            "\(mebibytes(scaled(16 << 20))) pushed at a host reading 64 KiB per 20 ms arrives intact "
                + String(format: "(%.0f s)", seconds)
        )
        if let peak = sampler.peakKiB {
            check(
                peak < 96 * 1024,
                "the relay's memory stays bounded while the writer outruns the reader (peak \(peak / 1024) MiB)"
            )
        }
    } else {
        check(false, "a flooding client connects")
    }
    flood.close()
    host.queue.sync { host.readDelay = 0 }

  }
  if wants("keys") {
    print("stress: small writes")
    // One write per key, as the app sends them, and pastes, at a program
    // that does not echo: no reply carries an ACK back, so a write held
    // back on its way into the relay listener would wait for a delayed one.
    let typist = Client(hostID: host.relayHostID)
    if typist.waitReady() {
        host.queue.sync { host.echoes = false }
        let patterns = [
            ("one key every 10 ms", 100, 1, 1, 0.010),
            ("three keys at once every 50 ms", 99, 1, 3, 0.050),
            ("a 20 KiB paste every 100 ms", 20, 20 * 1024, 1, 0.100),
            ("a 100 KiB paste every 100 ms", 10, 100 * 1024, 1, 0.100),
        ]
        for (label, count, size, together, gap) in patterns {
            guard let delays = writeDelays(typist, host: host, count: count, size: size, together: together, gap: gap) else {
                check(false, "\(label): every write arrives")
                continue
            }
            print(String(
                format: "    %@: arrives after %.1f ms (median), %.1f (p95), %.1f (most)",
                label,
                percentile(delays, 0.5),
                percentile(delays, 0.95),
                delays.last!,
            ))
        }
        host.queue.sync { host.echoes = true }
    } else {
        check(false, "a typing client connects")
    }
    typist.close()

  }
  if wants("vanish") {
    print("stress: clients that vanish")
    let vanishing = (0 ..< 20).map { _ in Client(hostID: host.relayHostID) }
    check(vanishing.map { $0.waitReady(20) }.allSatisfy { $0 }, "twenty clients connect")
    for client in vanishing {
        client.queue.async {
            client.connection.send(content: Data(count: 1 << 20), completion: .idempotent)
        }
    }
    Thread.sleep(forTimeInterval: 0.2)
    vanishing.forEach { $0.close() }
    check(
        waitUntil(30) { host.queue.sync { host.open } == 0 },
        "dropped mid-transfer, they leave nothing behind on the host"
    )
    let afterVanish = Client(hostID: host.relayHostID)
    check(afterVanish.waitReady() && afterVanish.roundTrip(1 << 20).ok, "and the next client is served")
    afterVanish.close()

  }
  if wants("dies") {
    print("stress: the relay dies under load")
    let doomed = (0 ..< 4).map { _ in Client(hostID: host.relayHostID) }
    _ = doomed.map { $0.waitReady() }
    let doomedResults = ResultsBox(count: doomed.count)
    let doomedGroup = DispatchGroup()
    for (index, client) in doomed.enumerated() {
        DispatchQueue.global().async(group: doomedGroup) {
            doomedResults.set(index, client.roundTrip(512 << 20, timeout: 60).ok)
        }
    }
    Thread.sleep(forTimeInterval: 1)
    if restartRelay() {
        let ended = doomedGroup.wait(timeout: .now() + 40) == .success
        check(ended, "transfers cut by the relay dying end instead of hanging")
        check(!doomedResults.any, "and report the loss")
        // A proxy in the way keeps a dead relay's legs open; the splice's
        // idle limit is what lets go then.
        let letGo = waitUntil(isExternal ? RelaySplice.idleLimit + 30 : 30) { host.queue.sync { host.open } == 0 }
        if !letGo {
            for second in 0 ..< 90 {
                let open = host.queue.sync { host.open }
                guard open > 0 else {
                    print("    the host let go after \(30 + second) s")
                    break
                }
                if second % 10 == 0 {
                    print("    still open on the host after \(30 + second) s: \(open) \(host.queue.sync { host.openStates })")
                }
                Thread.sleep(forTimeInterval: 1)
            }
        }
        check(letGo, "the host lets go of their connections")
        check(waitUntil(20 * slowFactor) { isListed(host.relayHostID) }, "the host is registered again")
        let revived = Client(hostID: host.relayHostID)
        check(revived.waitReady() && revived.roundTrip(4 << 20).ok, "and serves the next client")
        revived.close()
    } else {
        print("  skip (no way to restart this relay)")
    }
    doomed.forEach { $0.close() }
  }
}

host.queue.sync { link.stop() }
host.stop()
relayProcess?.stop()
if let relayProcess, failures == 0 {
    try? FileManager.default.removeItem(atPath: relayProcess.dataDirectory)
} else if let relayProcess {
    print("relay log: \(relayProcess.logPath)")
}
print(failures == 0 ? "relay harness passed" : "relay harness: \(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
