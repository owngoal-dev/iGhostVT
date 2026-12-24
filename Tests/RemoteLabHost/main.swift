import CryptoKit
import Darwin
import Dispatch
import Foundation
import Network
@preconcurrency import XPC

// remote-lab-host --state DIR --io PATH [--port N] [--relay FILE]
//
// A host for `remote-lab`, built from this checkout and run in one process
// without launchd: the real `RemoteClient` — `ighostvtd-remote`'s side of a
// device's connection, its output window included — behind a loopback TLS
// listener; the real `PeerRelay` and `IOSupervisor` — `ighostvtd` — behind
// an anonymous XPC listener; and the real `ighostvtd-io` at PATH as their
// child. Host-side flow control can so be timed end to end on this Mac,
// before and after a change, with no second iGhostVT installed or launched.
//
// It makes a device of its own and writes it to DIR/device.json, for
// `remote-lab latency --state DIR --direct 127.0.0.1:PORT`; it prints
// `listening on PORT` once ready, and runs until it is killed. With
// `--relay FILE` (a relay's `.vtrpsc`) it also registers with that relay as
// the real host does (`RelayLink`), for `--relay FILE`; it prints
// `registered with the relay` once it is.

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)
signal(SIGCHLD, SIG_DFL)
// Started in the background by a shell, this process has SIGINT and SIGQUIT
// ignored, and every shell it opens would inherit that: Ctrl-C would reach
// nothing. launchd starts the real daemon with both at their defaults.
signal(SIGINT, SIG_DFL)
signal(SIGQUIT, SIG_DFL)

var options: [String: String] = [:]
do {
    var rest = Array(CommandLine.arguments.dropFirst())
    while !rest.isEmpty {
        let key = rest.removeFirst()
        guard key.hasPrefix("--"), !rest.isEmpty else {
            fputs("usage: remote-lab-host --state DIR --io PATH [--port N] [--relay FILE]\n", stderr)
            exit(64)
        }
        options[String(key.dropFirst(2))] = rest.removeFirst()
    }
}

guard let state = options["state"], let ioBinary = options["io"] else {
    fputs("usage: remote-lab-host --state DIR --io PATH [--port N] [--relay FILE]\n", stderr)
    exit(64)
}
try? FileManager.default.createDirectory(atPath: state, withIntermediateDirectories: true)
// What the daemon and io write stays here, away from the live daemon's.
setenv("IGHOSTVT_DAEMON_LOG", state + "/ighostvtd.log", 1)
setenv("IGHOSTVT_SESSION_ID_STORE", state + "/session-ids", 1)

/// `remote-lab`'s `LabDevice`, field for field.
struct LabDevice: Codable {
    var deviceID: String
    var deviceKey: Data
    var hostID: String
    var hostName: String
}

let device = LabDevice(
    deviceID: UUID().uuidString,
    deviceKey: Data((0 ..< 32).map { _ in UInt8.random(in: 0 ... 255) }),
    // A relay knows hosts by UUID.
    hostID: UUID().uuidString,
    hostName: "Remote Lab Host",
)
FileManager.default.createFile(
    atPath: state + "/device.json",
    contents: try! JSONEncoder().encode(device),
    attributes: [.posixPermissions: 0o600],
)

// MARK: - ighostvtd

let control = DispatchQueue(label: "remote-lab-host.daemon", qos: .userInitiated, autoreleaseFrequency: .workItem)
IOSupervisor.idleExitDelay = .seconds(86400)
let supervisor = IOSupervisor(queue: control, executablePath: ioBinary)
supervisor.onShutdownExit = {
    fputs("remote-lab-host: ighostvtd-io exited\n", stderr)
    exit(1)
}
do {
    try control.sync { try supervisor.start() }
} catch {
    fputs("remote-lab-host: could not start \(ioBinary): \(error)\n", stderr)
    exit(1)
}
let remoteSupervisor = RemoteSupervisor(queue: control, executablePath: "/nonexistent")
let mcpSupervisor = MCPSupervisor(queue: control, executablePath: "/nonexistent")
nonisolated(unsafe) var peers: [UInt64: PeerRelay] = [:]
nonisolated(unsafe) var nextPeerID: UInt64 = 1
let daemonListener = xpc_connection_create(nil, control)
xpc_connection_set_event_handler(daemonListener) { event in
    guard xpc_get_type(event) == iGhostVTXPC.typeConnection else { return }
    let peerID = nextPeerID
    nextPeerID += 1
    let peer = PeerRelay(
        peerID: peerID,
        connection: event,
        clientPID: getpid(),
        isRemoteHelper: true,
        mcpSender: .otherClient,
        mayReloadHelpers: false,
        queue: control,
        supervisor: supervisor,
        remote: remoteSupervisor,
        mcp: mcpSupervisor,
        reloadHelpers: { _, answer in answer(XPCMessage.reply(.operationFailed), nil) },
    ) { peer in
        peers.removeValue(forKey: peer.peerID)
    }
    peers[peerID] = peer
    peer.activate()
}
xpc_connection_activate(daemonListener)

// MARK: - ighostvtd-remote

RemoteLog.sink = { line in print("remote: \(line)") }

let service = RemoteService(
    device: RemoteStore.Device(
        id: device.deviceID,
        name: device.hostName,
        key: device.deviceKey,
    ),
    hostID: device.hostID,
    daemon: xpc_endpoint_create(daemonListener),
)
let listenerKeys = [RemoteTLS.Key(identity: Data(device.deviceID.utf8), secret: device.deviceKey)]
let parameters = RemoteTLS.listenerParameters(keys: listenerKeys)
parameters.allowLocalEndpointReuse = true
parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: options["port"].flatMap { NWEndpoint.Port($0) } ?? ListenerPort.free())
guard let listener = try? NWListener(using: parameters) else {
    fputs("remote-lab-host: could not make the listener\n", stderr)
    exit(1)
}
listener.stateUpdateHandler = { state in
    switch state {
    case .ready:
        print("listening on \(listener.port?.rawValue ?? 0)")
    case let .failed(error):
        fputs("remote-lab-host: listener failed: \(error)\n", stderr)
        exit(1)
    default:
        break
    }
}
listener.newConnectionHandler = { connection in
    service.accept(connection)
}
listener.start(queue: service.queue)

// What the host would show as devices connected, on each change.
var lastConnectedCount = 0
func reportConnected() {
    service.queue.asyncAfter(deadline: .now() + 0.05) {
        let count = service.connectedCount
        if count != lastConnectedCount {
            lastConnectedCount = count
            print("connected \(count)")
        }
        reportConnected()
    }
}
reportConnected()

// MARK: - The relay

var relayLink: RelayLink?
if let path = options["relay"] {
    guard let data = FileManager.default.contents(atPath: path),
          let configuration = try? RelayConfiguration(data: data)
    else {
        fputs("remote-lab-host: cannot read the relay configuration \(path)\n", stderr)
        exit(1)
    }
    service.queue.sync {
        service.startRelayListener(RemoteTLS.listenerParameters(keys: listenerKeys))
        let link = try! RelayLink(
            service: service,
            configuration: configuration,
            hostKey: P256.Signing.PrivateKey().rawRepresentation,
        )
        link.start()
        relayLink = link
    }
    func reportRegistered() {
        service.queue.asyncAfter(deadline: .now() + 0.1) {
            guard relayLink?.state == .registered, service.relayListenerPort != nil else { return reportRegistered() }
            print("registered with the relay")
        }
    }
    reportRegistered()
}

withExtendedLifetime((listener, service, supervisor, daemonListener, relayLink)) {
    dispatchMain()
}
