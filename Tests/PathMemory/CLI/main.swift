import Foundation
import Network

// ighostvt-cli's side of RemotePathFile (RemoteDaemonClient): each command
// is a process of its own, so what one learns of direct the next one, and
// the app, start from. On loopback, with the relay a lab host on an
// ephemeral port and the host's last address one that answers nothing.

setvbuf(stdout, nil, _IOLBF, 0)

let directory = scratchDirectory("path-memory-cli")
let url = directory.appendingPathComponent(RemotePathFile.fileName)
AppFiles.directory = directory
let relay = LabHost()
AppFiles.relayConfiguration = relayConfiguration(to: relay.endpoint)
let host = pairedHost()
let network = RemotePathFile.currentNetwork(within: 1)

/// The relay was dialled with the last address, not after its head start.
let atOnce: TimeInterval = 0.2
let headStart: TimeInterval = 0.3

/// One command's connection: how long until the host answered its hello,
/// and how long until the relay heard from it.
func connect() -> (answered: TimeInterval, relayAfter: TimeInterval?) {
    let relayedBefore = relay.acceptedAt.count
    let start = Date()
    let client = try! RemoteDaemonClient.connect(to: host)
    let answered = Date().timeIntervalSince(start)
    client.cancel()
    let accepted = relay.acceptedAt
    return (answered, accepted.count > relayedBefore ? accepted[relayedBefore].timeIntervalSince(start) : nil)
}

print("path-memory-cli: the network a command runs on")
check(network != nil, "is named")

print("path-memory-cli: direct never answers, nothing remembered")
do {
    let (answered, relayAfter) = connect()
    print("        hello answered after \(milliseconds(answered))")
    check((relayAfter ?? 0) >= headStart - 0.01, "the relay is dialled after direct's head start")
    check(RemotePathFile.relayLeads(to: host, on: network, at: url), "direct, still racing when the relay answered, is marked")
}

print("path-memory-cli: the next command")
do {
    let (answered, relayAfter) = connect()
    print("        hello answered after \(milliseconds(answered))")
    check((relayAfter ?? .infinity) < atOnce, "dials the relay at once")
    check(answered < atOnce, "and is through without waiting out a head start")
}

print("path-memory-cli: what the app learned")
do {
    try? FileManager.default.removeItem(at: url)
    RemotePathFile.noteDirectFailed(to: host, on: network, at: url)
    let (_, relayAfter) = connect()
    check((relayAfter ?? .infinity) < atOnce, "a command starts from it")
}

relay.stop()
try? FileManager.default.removeItem(at: directory)

if failures == 0 {
    print("path-memory-cli: all passed")
} else {
    print("path-memory-cli: \(failures) failed")
    exit(1)
}
