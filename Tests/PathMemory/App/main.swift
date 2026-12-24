import Foundation
import Network
import XPC

// Where a paired host's direct address has stopped answering, kept per host
// and per network (RemotePathFile, RemotePathMemory), and what a link
// (RemoteDaemonLink) makes of it: on loopback, with the relay a lab host
// and the host's last address one that answers nothing.

setvbuf(stdout, nil, _IOLBF, 0)

let wifi = "wifi 192.0.2.1"
let elsewhere = "wifi 198.51.100.1"
let directory = scratchDirectory("path-memory")
let url = directory.appendingPathComponent(RemotePathFile.fileName)
PairedRemoteHostStore.directory = directory

/// Dials a link, says hello as every link does, and closes it: how long
/// until the hello's answer, and how long until the relay heard from it.
func connect(
    relay: LabHost,
    dialsReplacement: Bool = false,
    keep: ((RemoteDaemonLink) -> Void)? = nil,
) -> (answered: TimeInterval, relayAfter: TimeInterval?) {
    let relayedBefore = relay.acceptedAt.count
    let start = Date()
    let link = RemoteDaemonLink(
        hostID: hostID,
        queue: DispatchQueue(label: "path-memory.link"),
        dialsReplacement: dialsReplacement,
    )!
    link.activate { _ in }
    let answered = Locked<Date?>(nil)
    link.send(XPCWire.message(.hello)) { reply in
        if XPCWire.validReplyCode(of: reply) == .success {
            answered.value = Date()
        }
    }
    precondition(waitUntil(5) { answered.value != nil }, "the link says hello")
    let accepted = relay.acceptedAt
    let relayAfter = accepted.count > relayedBefore ? accepted[relayedBefore].timeIntervalSince(start) : nil
    if let keep {
        keep(link)
    } else {
        link.cancel()
    }
    return (answered.value!.timeIntervalSince(start), relayAfter)
}

/// The relay was dialled with the hello, not after direct's head start.
let atOnce: TimeInterval = 0.2
/// The head start direct has over the relay when Bonjour does not see the host.
let headStart: TimeInterval = 0.3

// A relaunch: this check run again, which dials once and says how long
// its hello took.
if let relayPort = ProcessInfo.processInfo.environment["PATH_MEMORY_RELAUNCH_RELAY_PORT"].flatMap(UInt16.init) {
    PairedRemoteHostStore.directory = URL(
        fileURLWithPath: ProcessInfo.processInfo.environment["PATH_MEMORY_RELAUNCH_DIRECTORY"]!
    )
    try? FileManager.default.removeItem(at: directory)
    NetworkPathWatcher.network = ProcessInfo.processInfo.environment["PATH_MEMORY_RELAUNCH_NETWORK"]
    Lab.paired = pairedHost()
    RelayConfigurationStore.current = relayConfiguration(to: .hostPort(
        host: "127.0.0.1",
        port: NWEndpoint.Port(rawValue: relayPort)!
    ))
    let start = Date()
    let link = RemoteDaemonLink(hostID: hostID, queue: DispatchQueue(label: "path-memory.relaunch"))!
    link.activate { _ in }
    let answered = Locked<Date?>(nil)
    link.send(XPCWire.message(.hello)) { reply in
        if XPCWire.validReplyCode(of: reply) == .success {
            answered.value = Date()
        }
    }
    guard waitUntil(5, { answered.value != nil }) else { exit(1) }
    print(answered.value!.timeIntervalSince(start))
    exit(0)
}

/// How long the hello of a link in a process of its own took.
func connectAfterRelaunch(relay: LabHost) -> TimeInterval? {
    guard case let .hostPort(_, port) = relay.endpoint else { return nil }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    process.environment = [
        "PATH_MEMORY_RELAUNCH_RELAY_PORT": "\(port.rawValue)",
        "PATH_MEMORY_RELAUNCH_DIRECTORY": directory.path,
        "PATH_MEMORY_RELAUNCH_NETWORK": NetworkPathWatcher.network ?? "",
    ]
    let output = Pipe()
    process.standardOutput = output
    try? process.run()
    process.waitUntilExit()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    guard process.terminationStatus == 0 else { return nil }
    return TimeInterval(text.trimmingCharacters(in: .whitespacesAndNewlines))
}

/// The file's inode and modification time: the same pair, the same write.
func stamp() -> String? {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return nil }
    return "\(info.st_ino) \(info.st_mtimespec.tv_sec) \(info.st_mtimespec.tv_nsec)"
}

func forget() {
    try? FileManager.default.removeItem(at: url)
}

// MARK: - The file

let host = pairedHost()
let other = PairedRemoteHost(
    id: "HOST-2",
    name: "another",
    deviceID: deviceID,
    deviceKey: Data(repeating: 7, count: 32),
    pairedAt: Date(),
)

print("path-memory: nothing remembered")
do {
    forget()
    check(!RemotePathFile.relayLeads(to: host, on: wifi, at: url), "direct leads")
    RemotePathFile.noteDirectAnswered(to: host, on: wifi, at: url)
    check(stamp() == nil, "and a direct answer writes nothing")
}

print("path-memory: direct fails on one network")
do {
    forget()
    RemotePathFile.noteDirectFailed(to: host, on: wifi, at: url)
    check(RemotePathFile.relayLeads(to: host, on: wifi, at: url), "the relay leads to that host there")
    check(!RemotePathFile.relayLeads(to: host, on: elsewhere, at: url), "not on another network")
    check(!RemotePathFile.relayLeads(to: other, on: wifi, at: url), "nor to another host")
    check(!RemotePathFile.relayLeads(to: host, on: nil, at: url), "nor with no network")
    let before = stamp()
    RemotePathFile.noteDirectFailed(to: host, on: nil, at: url)
    check(stamp() == before, "and with no network nothing is noted")
    let bytes = (try? Data(contentsOf: url)) ?? Data()
    let text = String(decoding: bytes, as: UTF8.self)
    check(
        !text.contains(hostID) && !text.contains("192.0.2.1") && !text.contains("wifi"),
        "the file names neither host nor network"
    )
    var info = stat()
    check(lstat(url.path, &info) == 0 && info.st_mode & 0o777 == 0o600, "and only this user reads it")
}

print("path-memory: direct keeps failing")
do {
    forget()
    let now = Date()
    RemotePathFile.noteDirectFailed(to: host, on: wifi, at: url, now: now)
    let first = stamp()
    RemotePathFile.noteDirectFailed(to: host, on: wifi, at: url, now: now.addingTimeInterval(60))
    check(stamp() == first, "within the hour the mark is not rewritten")
    let later = now.addingTimeInterval(RemotePathFile.renewalInterval + 1)
    RemotePathFile.noteDirectFailed(to: host, on: wifi, at: url, now: later)
    check(stamp() != first, "after it, it is renewed")
    check(
        RemotePathFile.relayLeads(
            to: host,
            on: wifi,
            at: url,
            now: later.addingTimeInterval(RemotePathFile.lifetime - 1)
        ),
        "and lasts its lifetime from then",
    )
}

print("path-memory: a mark ages out")
do {
    forget()
    let now = Date()
    RemotePathFile.noteDirectFailed(to: host, on: wifi, at: url, now: now)
    check(
        RemotePathFile.relayLeads(
            to: host,
            on: wifi,
            at: url,
            now: now.addingTimeInterval(RemotePathFile.lifetime - 1)
        ),
        "kept for its lifetime"
    )
    check(
        !RemotePathFile.relayLeads(
            to: host,
            on: wifi,
            at: url,
            now: now.addingTimeInterval(RemotePathFile.lifetime + 1)
        ),
        "forgotten after it"
    )
    check(
        !RemotePathFile.relayLeads(to: host, on: wifi, at: url, now: now.addingTimeInterval(-60)),
        "and one from a clock since set back counts for nothing"
    )
}

print("path-memory: more networks than it keeps")
do {
    forget()
    let now = Date()
    let count = RemotePathFile.capacity + 6
    for index in 0 ..< count {
        RemotePathFile.noteDirectFailed(
            to: host,
            on: "wifi 10.0.\(index).1",
            at: url,
            now: now.addingTimeInterval(Double(index))
        )
    }
    let marks = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [Any]
    check(marks?.count == RemotePathFile.capacity, "\(RemotePathFile.capacity) marks kept")
    let kept = (0 ..< count).filter {
        RemotePathFile.relayLeads(
            to: host,
            on: "wifi 10.0.\($0).1",
            at: url,
            now: now.addingTimeInterval(Double(count))
        )
    }
    check(kept == Array(6 ..< count), "the newest")
}

print("path-memory: direct answers on one of two networks")
do {
    forget()
    RemotePathFile.noteDirectFailed(to: host, on: wifi, at: url)
    RemotePathFile.noteDirectFailed(to: host, on: elsewhere, at: url)
    RemotePathFile.noteDirectAnswered(to: host, on: wifi, at: url)
    check(!RemotePathFile.relayLeads(to: host, on: wifi, at: url), "its mark is cleared")
    check(RemotePathFile.relayLeads(to: host, on: elsewhere, at: url), "the other's is kept")
}

print("path-memory: a file that is not ours")
do {
    forget()
    try? Data("not json".utf8).write(to: url)
    check(!RemotePathFile.relayLeads(to: host, on: wifi, at: url), "garbage is no marks")
    RemotePathFile.noteDirectFailed(to: host, on: wifi, at: url)
    check(RemotePathFile.relayLeads(to: host, on: wifi, at: url), "and the next failure replaces it")
    let target = directory.appendingPathComponent("elsewhere.json")
    forget()
    RemotePathFile.noteDirectFailed(to: host, on: wifi, at: url)
    try? FileManager.default.moveItem(at: url, to: target)
    try? FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
    check(!RemotePathFile.relayLeads(to: host, on: wifi, at: url), "a symlink at the name is not followed")
    let targetBefore = try? Data(contentsOf: target)
    RemotePathFile.noteDirectFailed(to: host, on: elsewhere, at: url)
    var info = stat()
    check(lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG, "a write replaces it")
    check((try? Data(contentsOf: target)) == targetBefore, "and leaves what it pointed at alone")
    try? FileManager.default.removeItem(at: target)
}

print("path-memory: the network changes while a link dials")
do {
    forget()
    NetworkPathWatcher.network = elsewhere
    RemotePathMemory.noteDirectFailed(to: host, on: wifi)
    check(
        !RemotePathMemory.relayLeads(to: host, on: wifi) && !RemotePathMemory.relayLeads(to: host, on: elsewhere),
        "what direct did on the old one is not noted"
    )
    RemotePathMemory.noteDirectFailed(to: host, on: elsewhere)
    NetworkPathWatcher.network = wifi
    RemotePathMemory.noteDirectAnswered(to: host, on: elsewhere)
    check(RemotePathMemory.relayLeads(to: host, on: elsewhere), "nor an answer")
}

// MARK: - A link's race

if let reason = raceCannotRun() {
    print("path-memory: the race skipped: \(reason)")
    try? FileManager.default.removeItem(at: directory)
    exit(failures == 0 ? 0 : 1)
}

let relay = LabHost()
/// The host at its last address, when that answers.
let direct = LabHost(port: NWEndpoint.Port(rawValue: RemoteAccess.port)!)
Lab.paired = host
RelayConfigurationStore.current = relayConfiguration(to: relay.endpoint)

print("path-memory: direct never answers, nothing remembered")
do {
    forget()
    NetworkPathWatcher.network = wifi
    let (answered, relayAfter) = connect(relay: relay)
    print("        hello answered after \(milliseconds(answered))")
    check((relayAfter ?? 0) >= headStart - 0.01, "the relay is dialled after direct's head start")
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "direct, still racing when the relay answered, is marked")
}

print("path-memory: the next link on that network")
do {
    let (answered, relayAfter) = connect(relay: relay)
    print("        hello answered after \(milliseconds(answered))")
    check((relayAfter ?? .infinity) < atOnce, "dials the relay at once")
    check(answered < atOnce, "and is through without waiting out a head start")
}

/// TLS on an OS that has no secret before the host's Finished.
func secretAfterFinishedOnly(_ connection: NWConnection) -> Data? {
    let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
    let agreed = metadata.flatMap { sec_protocol_metadata_get_negotiated_protocol($0.securityProtocolMetadata) }
    return agreed == nil ? RemoteTLS.exporterSecret(of: connection) : nil
}

print("path-memory: the relay leads, and TLS has no secret until the host's Finished")
do {
    let newer = LabHost(namesProtocol: true)
    RelayConfigurationStore.current = relayConfiguration(to: newer.endpoint)
    RemoteDaemonLink.exporterSecret = secretAfterFinishedOnly
    let (answered, relayAfter) = connect(relay: newer)
    print("        hello answered after \(milliseconds(answered))")
    check((relayAfter ?? .infinity) < atOnce && answered < atOnce, "the relay is dialled, and dialled again, at once")
    check(newer.acceptedAt.count == 2 && newer.requests.value == 1, "and the second connection carries the hello")
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "the mark stands")
    RemoteDaemonLink.exporterSecret = RemoteTLS.exporterSecret(of:)
    RemoteDaemonLink.falseStarts = true
    RelayConfigurationStore.current = relayConfiguration(to: relay.endpoint)
    newer.stop()
}

print("path-memory: the app launched again")
do {
    let answered = connectAfterRelaunch(relay: relay)
    print("        hello answered after \(answered.map(milliseconds) ?? "never")")
    check((answered ?? .infinity) < atOnce, "remembers, and dials the relay at once")
}

print("path-memory: direct answers again")
do {
    forget()
    RemotePathMemory.noteDirectFailed(to: host, on: wifi)
    Lab.paired = pairedHost(lastAddress: "127.0.0.1")
    let slowRelay = LabHost()
    slowRelay.answerHandshakes(after: 0.15)
    RelayConfigurationStore.current = relayConfiguration(to: slowRelay.endpoint)
    let directBefore = direct.acceptedAt.count
    let (answered, relayAfter) = connect(relay: slowRelay)
    print("        hello answered after \(milliseconds(answered))")
    check((relayAfter ?? .infinity) < atOnce, "the relay leads")
    check(direct.acceptedAt.count == directBefore + 1 && answered < 0.15, "direct, dialled beside it, wins")
    check(!RemotePathMemory.relayLeads(to: host, on: wifi), "and clears the mark")
    RelayConfigurationStore.current = relayConfiguration(to: relay.endpoint)
    slowRelay.stop()
}

print("path-memory: direct answers, slower than the relay, with a mark against it")
do {
    forget()
    let now = Date()
    RemotePathFile.noteDirectFailed(
        to: host,
        on: wifi,
        at: url,
        now: now.addingTimeInterval(-RemotePathFile.renewalInterval - 60)
    )
    direct.answerHandshakes(after: 0.08)
    let (answered, relayAfter) = connect(relay: relay)
    check((relayAfter ?? .infinity) < atOnce && answered < 0.08, "the relay leads, and wins")
    check(
        !RemotePathFile.relayLeads(
            to: host,
            on: wifi,
            at: url,
            now: now.addingTimeInterval(RemotePathFile.lifetime - 30)
        ),
        "direct, given no head start, does not renew the mark",
    )
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "nor clear it: it ages out")
}

print("path-memory: direct answers, slower than the relay, nothing remembered")
do {
    forget()
    let (answered, relayAfter) = connect(relay: relay)
    print("        hello answered after \(milliseconds(answered))")
    check(relayAfter == nil, "direct wins within its head start, alone")
    check(stamp() == nil, "and nothing is noted")
    direct.answerHandshakes(after: 0)
}

// A link chooses a path on the host's first frame, a round trip after TLS:
// meanwhile direct can get through as well, and is held with nothing sent.
// Who won is still settled as the first one gets through.

/// Direct lost by the clock, and answers when asked again.
func isCleared() -> Bool {
    waitUntil(3) { !RemotePathMemory.relayLeads(to: host, on: wifi) }
}

/// Direct handshakes once the relay has the next hello, and the relay
/// answers it once `event`. Asked again after that, direct waits for what
/// this returns to be set: its answer would clear the mark.
func directFollows(_ relay: LabHost, whichAnswersOnce event: @escaping () -> Bool) -> Locked<Bool> {
    let asked = relay.requests.value
    let answers = relay.answers.value
    let isMarkSeen = Locked(false)
    direct.answerHandshakes(once: {
        relay.requests.value > asked && (relay.answers.value == answers || isMarkSeen.value)
    })
    relay.answerRequests(once: event)
    return isMarkSeen
}

/// Direct was asked again, the second of its connections since `accepted`,
/// and that is over.
func isAskedAgain(since accepted: Int) -> Bool {
    waitUntil(3) { direct.acceptedAt.count == accepted + 2 && direct.open.value == 0 }
}

print("path-memory: direct gets through while the relay, first through, has yet to answer")
do {
    forget()
    let requests = direct.requests.value
    let through = direct.through.value
    let accepted = direct.acceptedAt.count
    let isMarkSeen = directFollows(relay) { direct.through.value > through }
    let (answered, relayAfter) = connect(relay: relay)
    print("        hello answered after \(milliseconds(answered))")
    check((relayAfter ?? 0) >= headStart - 0.01, "the relay is dialled after direct's head start")
    check(
        direct.through.value == through + 1 && direct.requests.value == requests,
        "and answers with direct through, and sent nothing"
    )
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "direct, through too late despite its head start, is marked")
    isMarkSeen.value = true
    check(isAskedAgain(since: accepted), "and asked again")
}

print("path-memory: direct, held, is closed by the host before the relay answers")
do {
    direct.closeUnused(true)
    for isRelayLed in [false, true] {
        forget()
        if isRelayLed {
            RemotePathFile.noteDirectFailed(
                to: host,
                on: wifi,
                at: url,
                now: Date().addingTimeInterval(-RemotePathFile.renewalInterval - 60)
            )
        }
        let before = stamp()
        let unused = direct.unused.value
        let accepted = direct.acceptedAt.count
        let isMarkSeen = directFollows(relay) { direct.unused.value > unused }
        let (_, relayAfter) = connect(relay: relay)
        check(direct.unused.value == unused + 1, "direct is closed, and the relay answers")
        if isRelayLed {
            check(
                (relayAfter ?? .infinity) < headStart && stamp() == before,
                "where it had no head start, its mark is not renewed"
            )
        } else {
            check(
                (relayAfter ?? 0) >= headStart - 0.01 && RemotePathMemory.relayLeads(to: host, on: wifi),
                "where it had one, it is marked all the same"
            )
            isMarkSeen.value = true
            check(isAskedAgain(since: accepted), "and asked again")
        }
    }
    direct.closeUnused(false)
}

print("path-memory: the relay, first through, closes before it answers")
do {
    let closing = LabHost()
    closing.closeUnanswered()
    RelayConfigurationStore.current = relayConfiguration(to: closing.endpoint)
    forget()
    RemotePathMemory.noteDirectFailed(to: host, on: wifi)
    let through = direct.through.value
    _ = directFollows(closing) { direct.through.value > through }
    let (answered, _) = connect(relay: closing)
    print("        hello answered after \(milliseconds(answered))")
    check(closing.requests.value == 1, "the relay leads, and is asked first")
    check(!RemotePathMemory.relayLeads(to: host, on: wifi), "direct, held, answers then, and clears the mark")
    closing.stop()
    RelayConfigurationStore.current = relayConfiguration(to: relay.endpoint)
    relay.answerRequests(once: nil)
    direct.answerHandshakes(once: nil)
}

print("path-memory: direct is through, and closes before it answers")
do {
    forget()
    direct.closeUnanswered()
    let requests = direct.requests.value
    let (answered, relayAfter) = connect(relay: relay)
    print("        hello answered after \(milliseconds(answered))")
    check(
        direct.requests.value == requests + 1 && (relayAfter ?? .infinity) < headStart - 0.1,
        "the relay is dialled once it has"
    )
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "and direct is marked")
    direct.closeUnanswered(false)
}

// A host slow to answer is slow on both paths. With the relay the nearer,
// its answer comes first, as it would were direct to lead nowhere.

print("path-memory: the host stalls once asked, then answers on both paths, the relay first")
do {
    forget()
    let asked = relay.requests.value
    let answers = relay.answers.value
    relay.answerRequests(once: { relay.requests.value > asked })
    direct.answerRequests(once: { relay.answers.value > answers })
    let (answered, _) = connect(relay: relay)
    print("        hello answered after \(milliseconds(answered))")
    check(
        answered > 2 && relay.requests.value == asked + 1,
        "the relay is asked once direct has had its time, and answers"
    )
    check(isCleared(), "direct, which answers now too, is not left marked")
    check(waitUntil(1) { direct.open.value == 0 }, "nor any connection to it left open")
}

print("path-memory: the host stalls before TLS is through, then on both paths, the relay first")
do {
    forget()
    let asked = relay.requests.value
    let stallsUntil = Date().addingTimeInterval(2 * headStart)
    relay.answerHandshakes(once: { Date() >= stallsUntil })
    relay.answerRequests(once: nil)
    direct.answerHandshakes(once: { relay.requests.value > asked })
    direct.answerRequests(once: nil)
    let (answered, _) = connect(relay: relay)
    print("        hello answered after \(milliseconds(answered))")
    check(relay.requests.value == asked + 1, "the relay is through first, and answers")
    check(isCleared(), "direct, which answers now too, is not left marked")
    relay.answerHandshakes(once: nil)
    direct.answerHandshakes(once: nil)
}

print("path-memory: direct is the slower path, by more than its head start")
do {
    forget()
    direct.answerHandshakes(after: 1)
    let (answered, _) = connect(relay: relay)
    print("        hello answered after \(milliseconds(answered))")
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "direct is marked")
    Thread.sleep(forTimeInterval: 1.3)
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "and stays so: asked again, it takes as long")
    direct.answerHandshakes(after: 0)
}

print("path-memory: direct gets through, and never answers")
do {
    forget()
    let isSilent = Locked(true)
    direct.answerRequests(once: { !isSilent.value })
    let (answered, _) = connect(relay: relay)
    print("        hello answered after \(milliseconds(answered))")
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "direct is marked")
    let (_, relayAfter) = connect(relay: relay)
    check((relayAfter ?? .infinity) < atOnce, "and the next link dials the relay at once")
    Thread.sleep(forTimeInterval: answered + 0.3)
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "the mark stays: asked again, direct is as silent")
    check(waitUntil(3) { direct.open.value == 0 }, "and no connection to it is left open")
    isSilent.value = false
    direct.answerRequests(once: nil)
}

// No other path did better: neither says anything of direct.
for networkChanges in [false, true] {
    print("path-memory: \(networkChanges ? "the network changes, and no path answers" : "direct, the only path, gets through and never answers")")
    forget()
    let limit = RemoteDaemonLink.candidateAnswerLimit
    let isSilent = Locked(true)
    direct.answerRequests(once: { !isSilent.value })
    relay.answerRequests(once: { !isSilent.value })
    if !networkChanges {
        RemoteDaemonLink.candidateAnswerLimit = 1
        RelayConfigurationStore.current = nil
    }
    let through = (direct: direct.through.value, relay: relay.through.value)
    let isLost = Locked(false)
    let link = RemoteDaemonLink(hostID: hostID, queue: DispatchQueue(label: "path-memory.unanswered"))!
    link.activate { _ in isLost.value = true }
    link.send(XPCWire.message(.hello)) { _ in }
    if networkChanges {
        check(
            waitUntil(3) { direct.through.value > through.direct && relay.through.value > through.relay },
            "both are through"
        )
        NotificationCenter.default.post(
            name: NetworkPathWatcher.pathDidChange,
            object: nil,
            userInfo: [NetworkPathWatcher.isSatisfiedKey: true, NetworkPathWatcher.isExpensiveKey: false],
        )
    }
    check(waitUntil(RemoteAccess.pathChangeReplyLimit + 3) { isLost.value }, "the link is lost")
    check(direct.through.value > through.direct && stamp() == nil, "with nothing noted against direct")
    link.cancel()
    isSilent.value = false
    RemoteDaemonLink.candidateAnswerLimit = limit
    RelayConfigurationStore.current = relayConfiguration(to: relay.endpoint)
    direct.answerRequests(once: nil)
    relay.answerRequests(once: nil)
}

// Where Bonjour sees the host is dialled instead of the last address: what
// becomes of it says nothing of that one, which a mark is about.

print("path-memory: Bonjour's address refused, or answering nothing, the last one never dialled")
do {
    let gone = LabHost()
    gone.stop()
    let unanswered = NWEndpoint.hostPort(
        host: NWEndpoint.Host(unansweredAddress),
        port: NWEndpoint.Port(rawValue: RemoteAccess.port)!
    )
    for (endpoint, outcome) in [(gone.endpoint!, "refused"), (unanswered, "answering nothing")] {
        forget()
        Lab.bonjour = endpoint
        let dialled = direct.acceptedAt.count
        let (answered, _) = connect(relay: relay)
        print("        \(outcome): hello answered after \(milliseconds(answered))")
        check(stamp() == nil, "nothing is noted against direct")
        Lab.bonjour = nil
        check(direct.acceptedAt.count == dialled, "whose last address was not dialled")
        let (_, relayAfter) = connect(relay: relay)
        check(
            relayAfter == nil && direct.acceptedAt.count == dialled + 1,
            "and answers the next link, within its head start"
        )
    }
}

print("path-memory: direct refused")
do {
    forget()
    direct.stop()
    let (_, relayAfter) = connect(relay: relay)
    check((relayAfter ?? .infinity) < headStart - 0.1, "the relay is dialled once direct is refused")
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "and direct is marked")
    Lab.paired = host
}

print("path-memory: no secret until the host's Finished, and direct, dialled again after the relay, closes before it answers")
do {
    forget()
    let closing = LabHost(port: NWEndpoint.Port(rawValue: RemoteAccess.port)!, namesProtocol: true)
    closing.closeUnanswered()
    let relayed = relay.acceptedAt.count
    // Direct waits until the relay is dialled, and the relay until direct
    // is asked.
    closing.answerHandshakes(once: { relay.acceptedAt.count > relayed })
    relay.answerHandshakes(once: { closing.requests.value > 0 })
    Lab.paired = pairedHost(lastAddress: "127.0.0.1")
    RemoteDaemonLink.exporterSecret = secretAfterFinishedOnly
    _ = connect(relay: relay)
    check(closing.acceptedAt.count == 2 && closing.requests.value == 1, "direct is asked over its second connection")
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "and is marked: it closed, which is not losing by the clock")
    RemoteDaemonLink.exporterSecret = RemoteTLS.exporterSecret(of:)
    RemoteDaemonLink.falseStarts = true
    Lab.paired = host
    relay.answerHandshakes(once: nil)
    closing.stop()
}

print("path-memory: no secret until the host's Finished, and direct, dialled again after the relay, is still not through when that answers")
do {
    forget()
    let newer = LabHost(port: NWEndpoint.Port(rawValue: RemoteAccess.port)!, namesProtocol: true)
    let relayed = relay.acceptedAt.count
    let answers = relay.answers.value
    // By events, as delays fall due together where the machine pauses:
    // direct waits until the relay is dialled, the relay until direct is
    // dialled again, and that second connection until the relay answers.
    newer.answerHandshakes(once: {
        newer.acceptedAt.count == 1 ? relay.acceptedAt.count > relayed : relay.answers.value > answers
    })
    relay.answerHandshakes(once: { newer.acceptedAt.count == 2 })
    Lab.paired = pairedHost(lastAddress: "127.0.0.1")
    RemoteDaemonLink.exporterSecret = secretAfterFinishedOnly
    var link: RemoteDaemonLink?
    _ = connect(relay: relay) { link = $0 }
    // Long enough for direct to get through now, and be asked.
    let isAsked = waitUntil(0.3) { newer.requests.value > 0 }
    check(newer.acceptedAt.count == 2 && !isAsked, "direct was dialled twice, and asked nothing")
    check(stamp() == nil, "and nothing is noted against it: it had no head start")
    RemoteDaemonLink.exporterSecret = RemoteTLS.exporterSecret(of:)
    RemoteDaemonLink.falseStarts = true
    Lab.paired = host
    relay.answerHandshakes(once: nil)
    newer.answerHandshakes(once: nil)
    link?.cancel()
    newer.stop()
}

print("path-memory: another network")
do {
    NetworkPathWatcher.network = elsewhere
    let (_, relayAfter) = connect(relay: relay)
    check((relayAfter ?? 0) >= headStart - 0.01, "direct has its head start there")
    check(RemotePathMemory.relayLeads(to: host, on: elsewhere), "and is marked there once it loses")
    NetworkPathWatcher.network = wifi
}

print("path-memory: Bonjour sees the host")
do {
    let bonjour = LabHost()
    Lab.bonjour = bonjour.endpoint
    RemotePathMemory.noteDirectFailed(to: host, on: wifi)
    check(RemotePathMemory.relayLeads(to: host, on: wifi), "with a mark against direct")
    let (answered, relayAfter) = connect(relay: relay)
    print("        hello answered after \(milliseconds(answered))")
    check(bonjour.acceptedAt.count == 1 && relayAfter == nil, "direct leads, and answers alone")
    check(!RemotePathMemory.relayLeads(to: host, on: wifi), "its answer clears the mark")
    Lab.bonjour = nil
    bonjour.stop()
}

print("path-memory: a relayed link moves to direct when Bonjour finds the host")
do {
    RemotePathMemory.noteDirectFailed(to: host, on: wifi)
    let bonjour = LabHost()
    let offered = Locked(false)
    var kept: RemoteDaemonLink?
    let (_, relayAfter) = connect(relay: relay, dialsReplacement: true) { link in
        link.offerBetterConnections { offered.value = true }
        kept = link
    }
    check((relayAfter ?? .infinity) < atOnce, "the relay leads")
    Thread.sleep(forTimeInterval: 0.1)
    Lab.bonjour = bonjour.endpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    check(waitUntil(3) { offered.value }, "direct is offered once Bonjour finds the host")
    check(!RemotePathMemory.relayLeads(to: host, on: wifi), "and clears the mark")
    kept?.cancel()
    Lab.bonjour = nil
    bonjour.stop()
}

// Dialled when direct did not answer; it does by the time the spare has an
// owner, and Bonjour, as behind a VPN, says nothing of it.
print("path-memory: a relayed spare, and direct answers at the last address by the time it is used")
do {
    forget()
    Lab.paired = pairedHost(lastAddress: "127.0.0.1")
    let isThrough = Locked(false)
    let queue = DispatchQueue(label: "path-memory.spare")
    let spare = RemoteDaemonLink.makeSpare(hostID: hostID, queue: queue) { _, isAnswered in
        isThrough.value = isAnswered
    }!
    check(waitUntil(3) { isThrough.value }, "the spare is through the relay")
    let back = LabHost(port: NWEndpoint.Port(rawValue: RemoteAccess.port)!)
    let answered = Locked(false)
    let offered = Locked(false)
    spare.activate { _ in }
    spare.send(XPCWire.message(.hello)) { reply in
        answered.value = XPCWire.validReplyCode(of: reply) == .success
        spare.offerBetterConnections { offered.value = true }
    }
    check(waitUntil(3) { answered.value }, "its owner's hello is answered")
    check(waitUntil(3) { offered.value } && back.acceptedAt.count == 1, "and direct is offered")
    spare.cancel()
    back.stop()
    Lab.paired = host
}

// A spare outlives what it was dialled with: another link has noted a new
// last address since, and only there does the host answer by now.
print("path-memory: a relayed spare that died unnoticed, and a last address noted since it was dialled")
do {
    forget()
    let isThrough = Locked(false)
    let queue = DispatchQueue(label: "path-memory.spare")
    let spare = RemoteDaemonLink.makeSpare(hostID: hostID, queue: queue) { _, isAnswered in
        isThrough.value = isAnswered
    }!
    check(waitUntil(3) { isThrough.value }, "the spare is through the relay")
    relay.answerRequests(once: { false })
    Lab.paired = pairedHost(lastAddress: "127.0.0.1")
    let back = LabHost(port: NWEndpoint.Port(rawValue: RemoteAccess.port)!)
    let answered = Locked(false)
    let start = Date()
    spare.activate { _ in }
    spare.send(XPCWire.message(.hello)) { reply in
        answered.value = XPCWire.validReplyCode(of: reply) == .success
    }
    check(waitUntil(5) { answered.value }, "its owner's hello is answered at the new address")
    print("        hello answered after \(milliseconds(Date().timeIntervalSince(start)))")
    spare.cancel()
    back.stop()
    relay.answerRequests(once: nil)
    Lab.paired = host
}

// Direct lost a spare's own dial to the relay by the clock alone, and is
// asked again (`askDirectAgain`): that hello must not count with the host
// as a device connected either.
print("path-memory: a spare's dial asks direct again")
do {
    forget()
    Lab.paired = pairedHost(lastAddress: "127.0.0.1")
    let isThrough = Locked(false)
    // Direct gets through the second time: once the spare is.
    let late = LabHost(port: NWEndpoint.Port(rawValue: RemoteAccess.port)!)
    late.answerHandshakes(once: { isThrough.value })
    let spare = RemoteDaemonLink.makeSpare(hostID: hostID, queue: DispatchQueue(label: "path-memory.spare")) { _, isAnswered in
        isThrough.value = isAnswered
    }!
    check(waitUntil(3) { isThrough.value }, "the spare is through the relay")
    check(waitUntil(3) { late.requests.value == 1 }, "direct is asked again")
    check(late.spareHellos.value == 1, "with a hello marked spare")
    spare.cancel()
    late.stop()
    Lab.paired = host
}

print("path-memory: no network reported yet")
do {
    forget()
    NetworkPathWatcher.network = nil
    let (_, relayAfter) = connect(relay: relay)
    check((relayAfter ?? 0) >= headStart - 0.01, "direct has its head start")
    check(stamp() == nil, "and nothing is noted")
}

relay.stop()
try? FileManager.default.removeItem(at: directory)

if failures == 0 {
    print("path-memory: all passed")
} else {
    print("path-memory: \(failures) failed")
    exit(1)
}
