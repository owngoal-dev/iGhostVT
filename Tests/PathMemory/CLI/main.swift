import Foundation
import Network

// ighostvt-cli's side of RemotePathFile (RemoteDaemonClient): each command
// is a process of its own, so what one learns of direct the next one, and
// the app, start from. On loopback, with the relay a lab host and
// the host's last address one that answers nothing.

setvbuf(stdout, nil, _IOLBF, 0)

if let reason = raceCannotRun() {
    print("path-memory-cli: skipped: \(reason)")
    exit(0)
}

let directory = scratchDirectory("path-memory-cli")
let url = directory.appendingPathComponent(RemotePathFile.fileName)
AppFiles.directory = directory
let relay = LabHost()
AppFiles.relayConfiguration = relayConfiguration(to: relay.endpoint)
/// The host at its last address, when that answers.
let direct = LabHost(port: NWEndpoint.Port(rawValue: RemoteAccess.port)!)
var host = pairedHost()
let network = RemotePathFile.currentNetwork(within: 1)

/// The relay was dialled with the last address, not after its head start.
let atOnce: TimeInterval = 0.2
let headStart: TimeInterval = 0.3

/// One command's connection: how long until the host answered its hello,
/// and how long until the relay heard from it.
func connect(relay: LabHost = relay) -> (answered: TimeInterval, relayAfter: TimeInterval?) {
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
    check(
        RemotePathFile.relayLeads(to: host, on: network, at: url),
        "direct, still racing when the relay answered, is marked"
    )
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

print("path-memory-cli: direct answers again")
do {
    host = pairedHost(lastAddress: "127.0.0.1")
    let slowRelay = LabHost()
    slowRelay.answerHandshakes(after: 0.15)
    AppFiles.relayConfiguration = relayConfiguration(to: slowRelay.endpoint)
    let directBefore = direct.acceptedAt.count
    let (answered, relayAfter) = connect(relay: slowRelay)
    check((relayAfter ?? .infinity) < atOnce, "the relay leads")
    check(direct.acceptedAt.count == directBefore + 1 && answered < 0.15, "direct, dialled beside it, wins")
    check(!RemotePathFile.relayLeads(to: host, on: network, at: url), "and clears the mark")
    AppFiles.relayConfiguration = relayConfiguration(to: relay.endpoint)
    slowRelay.stop()
}

print("path-memory-cli: direct answers, slower than the relay, with a mark against it")
do {
    let now = Date()
    RemotePathFile.noteDirectFailed(
        to: host,
        on: network,
        at: url,
        now: now.addingTimeInterval(-RemotePathFile.renewalInterval - 60)
    )
    direct.answerHandshakes(after: 0.08)
    let (answered, relayAfter) = connect()
    check((relayAfter ?? .infinity) < atOnce && answered < 0.08, "the relay leads, and wins")
    check(
        !RemotePathFile.relayLeads(
            to: host,
            on: network,
            at: url,
            now: now.addingTimeInterval(RemotePathFile.lifetime - 30)
        ),
        "direct, given no head start, does not renew the mark",
    )
    direct.answerHandshakes(after: 0)
}

// A host slow to answer is slow on both paths. Where the relay is the
// nearer it gets through first, as it would were direct to lead nowhere;
// direct gets through soon after, before the command is done.
print("path-memory-cli: the host stalls, then answers on both paths, the relay first")
do {
    try? FileManager.default.removeItem(at: url)
    let (asked, directThrough) = (relay.requests.value, direct.through.value)
    let stallsUntil = Date().addingTimeInterval(2 * headStart)
    relay.answerHandshakes(once: { Date() >= stallsUntil })
    // The hello follows the relay's win; direct has a head start from there.
    direct.answerHandshakes(once: { relay.requests.value > asked }, settles: false)
    // Or a second later, should direct have been given up.
    relay.answerRequests(once: { direct.through.value > directThrough || Date() >= stallsUntil + 1 })
    let (answered, _) = connect()
    print("        hello answered after \(milliseconds(answered))")
    check(answered > 2 * headStart && relay.requests.value > 0, "the relay is through first, and answers")
    check(direct.through.value == directThrough + 1, "direct is through before the command is done")
    check(!RemotePathFile.relayLeads(to: host, on: network, at: url), "and is not marked")
    relay.answerHandshakes(once: nil)
    direct.answerHandshakes(once: nil)
    relay.answerRequests(once: nil)
}

print("path-memory-cli: direct is the slower path, by more than its head start")
do {
    try? FileManager.default.removeItem(at: url)
    direct.answerHandshakes(after: 1)
    _ = connect()
    check(
        RemotePathFile.relayLeads(to: host, on: network, at: url),
        "the command is done before direct is through, and marks it"
    )
    let (_, relayAfter) = connect()
    check((relayAfter ?? .infinity) < atOnce, "the next command dials the relay at once")

    // Here the relay takes a while too: the head start direct is given
    // past its win is not as long as the relay took. Direct gets through
    // between the two, counted from the win, however late that is.
    try? FileManager.default.removeItem(at: url)
    let directThrough = direct.through.value
    let wonAt = Locked(Date.distantFuture)
    relay.answerHandshakes(after: 1.5)
    direct.answerHandshakes(after: 0)
    direct.answerHandshakes(once: { Date() >= wonAt.value + 1.2 })
    let client = try! RemoteDaemonClient.connect(to: host)
    wonAt.value = Date()
    let isMarked = { RemotePathFile.relayLeads(to: host, on: network, at: url) }
    _ = waitUntil(5) { isMarked() || direct.through.value > directThrough }
    check(isMarked(), "a command that goes on marks it all the same")
    if let markedAt = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date {
        print("        marked \(milliseconds(markedAt.timeIntervalSince(wonAt.value))) after the relay answered")
    }
    client.cancel()
    relay.answerHandshakes(after: 0)
    direct.answerHandshakes(once: nil)
}

print("path-memory-cli: Bonjour's address refused, the last one answering")
do {
    try? FileManager.default.removeItem(at: url)
    let gone = LabHost()
    gone.stop()
    HostBrowser.endpoint = gone.endpoint
    direct.answerHandshakes(after: 0.15)
    let directBefore = direct.acceptedAt.count
    let (answered, relayAfter) = connect()
    print("        hello answered after \(milliseconds(answered))")
    check((relayAfter ?? .infinity) < atOnce, "the relay is dialled once Bonjour's address is refused")
    check(direct.acceptedAt.count == directBefore + 1 && answered < 0.15, "and wins, the last address still racing")
    check(!RemotePathFile.relayLeads(to: host, on: network, at: url), "direct, its head start cut short, is not marked")

    relay.answerHandshakes(after: headStart + 0.05)
    direct.answerHandshakes(after: 1)
    let late = connect().answered
    print("        hello answered after \(milliseconds(late))")
    check(late > headStart && late < 1, "the relay, dialled early, wins once the head start would have been over")
    check(!RemotePathFile.relayLeads(to: host, on: network, at: url), "and direct is still not marked")
    relay.answerHandshakes(after: 0)
    direct.answerHandshakes(after: 0)
    HostBrowser.endpoint = nil
}

print("path-memory-cli: no last address, Bonjour's answering nothing")
do {
    try? FileManager.default.removeItem(at: url)
    HostBrowser.endpoint = .hostPort(
        host: NWEndpoint.Host(unansweredAddress),
        port: NWEndpoint.Port(rawValue: RemoteAccess.port)!
    )
    host = pairedHost(lastAddress: nil)
    let (_, relayAfter) = connect()
    check((relayAfter ?? .infinity) < atOnce, "the relay is dialled at once, and wins")
    check(!RemotePathFile.relayLeads(to: host, on: network, at: url), "direct, dialled after it, is not marked")
    host = pairedHost(lastAddress: "127.0.0.1")
    HostBrowser.endpoint = nil
}

print("path-memory-cli: direct refused")
do {
    try? FileManager.default.removeItem(at: url)
    direct.stop()
    let (_, relayAfter) = connect()
    check((relayAfter ?? .infinity) < headStart, "the relay is dialled once direct is refused")
    check(RemotePathFile.relayLeads(to: host, on: network, at: url), "and direct is marked")
}

print("path-memory-cli: direct refused after the relay won, the command going on")
do {
    try? FileManager.default.removeItem(at: url)
    let late = LabHost(port: NWEndpoint.Port(rawValue: RemoteAccess.port)!)
    late.answerHandshakes(after: 5)
    let client = try! RemoteDaemonClient.connect(to: host)
    check(late.acceptedAt.count == 1 && late.through.value == 0, "direct is still racing")
    late.stop()
    // Well inside the head start it has after the relay's win.
    check(
        waitUntil(0.15) { RemotePathFile.relayLeads(to: host, on: network, at: url) },
        "and is marked as soon as it is refused"
    )
    client.cancel()
}

relay.stop()
try? FileManager.default.removeItem(at: directory)

if failures == 0 {
    print("path-memory-cli: all passed")
} else {
    print("path-memory-cli: \(failures) failed")
    exit(1)
}
