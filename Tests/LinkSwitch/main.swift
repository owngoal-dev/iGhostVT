import CryptoKit
import Dispatch
import Foundation
import Network
import XPC

// A remote link (RemoteDaemonLink) when the network changes under it, on
// loopback and a free port — never RemoteAccess.port, and never the
// user's own daemon — against a TLS-PSK host that can go quiet, answer late,
// or drop the connection: when the link dials a replacement, when it gives
// the old connection up, that the owner reattaches over the replacement with
// a hello as its first frame, and that a connection the host still answers
// on is kept, however late. (A connection whose route goes away cannot be
// staged on loopback; LinkDoubt's own test covers that decision.)

var failures = 0

func check(_ condition: Bool, _ description: String) {
    if condition {
        print("  ok   \(description)")
    } else {
        failures += 1
        print("  FAIL \(description)")
        AppLog.printKept()
    }
}

func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return true
        }
        Thread.sleep(forTimeInterval: 0.005)
    }
    return condition()
}

func milliseconds(_ seconds: TimeInterval) -> String {
    String(format: "%.0f ms", seconds * 1000)
}

let deviceKey = Data(SHA256.hash(data: Data("device".utf8)))
let deviceID = "DEVICE-1"
let hostID = "HOST-1"
// Spares only where a case sets the conditions for them (`runSpareCases`).
RemoteSpareLinks.watchesSystem = false
RemoteSpareLinks.useGrace = 1.5

LoopbackHost.paired = PairedRemoteHost(
    id: hostID,
    name: "loopback",
    deviceID: deviceID,
    deviceKey: deviceKey,
    pairedAt: Date(),
)

/// Answers every request with success, as a host answers hello and ping.
final class Host: @unchecked Sendable {
    enum Answer {
        case now
        case never
        case after(TimeInterval)
    }

    final class Client {
        let frames: RemoteFrameConnection
        var answer: Answer
        var operations: [UInt64] = []
        var isReady = false
        var isClosed = false

        init(frames: RemoteFrameConnection, answer: Answer) {
            self.frames = frames
            self.answer = answer
        }
    }

    /// Confined to `queue`, as is everything below.
    let queue = DispatchQueue(label: "link-switch.host")
    private let listener: NWListener
    private(set) var clients: [Client] = []
    private var isListening = false

    init() {
        let keys = [RemoteTLS.Key(identity: Data(deviceID.utf8), secret: deviceKey)]
        listener = try! NWListener(using: RemoteTLS.parameters(keys: keys), on: ListenerPort.free())
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.isListening = true
            }
        }
        listener.start(queue: queue)
        _ = waitUntil(5) { queue.sync { isListening } }
        LoopbackHost.endpoint = .hostPort(host: "127.0.0.1", port: listener.port!)
    }

    private func accept(_ connection: NWConnection) {
        let frames = RemoteFrameConnection(connection: connection, queue: queue)
        let client = Client(frames: frames, answer: .now)
        clients.append(client)
        frames.onReady = { client.isReady = true }
        frames.onClosed = { _ in client.isClosed = true }
        frames.onFrame = { [queue] header, object in
            client.operations.append(xpc_dictionary_get_uint64(object, iGhostVTWireKey.operation))
            guard header.tag != 0 else { return }
            let reply = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_uint64(reply, iGhostVTWireKey.version, iGhostVTProtocol.version)
            xpc_dictionary_set_int64(reply, iGhostVTWireKey.code, iGhostVTReplyCode.success.rawValue)
            switch client.answer {
            case .now:
                frames.send(.reply, tag: header.tag, object: reply)
            case .never:
                break
            case let .after(delay):
                queue.asyncAfter(deadline: .now() + delay) {
                    frames.send(.reply, tag: header.tag, object: reply)
                }
            }
        }
        frames.start()
    }

    /// Output on the client's connection, as a session sends it.
    func sendOutput(toClient index: Int) {
        let event = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(event, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_uint64(event, iGhostVTWireKey.event, iGhostVTEvent.output.rawValue)
        clients[index].frames.send(.event, tag: 0, object: event)
    }

    func read<T>(_ body: (Host) -> T) -> T {
        queue.sync { body(self) }
    }

    func stop() {
        queue.sync {
            for client in clients {
                client.frames.close(reason: "done")
            }
            listener.cancel()
        }
    }
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.withLock { body(&stored) }
    }
}

/// When the answer came, and whether it was the host's success.
func request(_ link: DaemonLink, _ operation: iGhostVTOperation) -> Locked<(at: Date, isSuccess: Bool)?> {
    let answer = Locked<(at: Date, isSuccess: Bool)?>(nil)
    link.send(XPCWire.message(operation)) { reply in
        answer.value = (Date(), XPCWire.validReplyCode(of: reply) == .success)
    }
    return answer
}

/// A link that said hello, owned as XPCDaemonTransport owns one: on
/// `.lost`, on the link's queue, it takes the replacement.
struct Owned {
    let link: RemoteDaemonLink
    let lostAt = Locked<Date?>(nil)
    let replacement = Locked<DaemonLink?>(nil)
    let messages = Locked(0)
}

func own(dialsReplacement: Bool) -> Owned {
    let link = RemoteDaemonLink(
        hostID: hostID,
        queue: DispatchQueue(label: "link-switch.link"),
        dialsReplacement: dialsReplacement,
    )!
    let owned = Owned(link: link)
    link.activate { [link] event in
        switch event {
        case .lost:
            owned.replacement.value = link.takeReplacement()
            owned.lostAt.value = Date()
        case .message:
            owned.messages.value += 1
        }
    }
    let hello = request(link, .hello)
    precondition(waitUntil(5) { hello.value?.isSuccess == true }, "the loopback host answers a hello")
    // Settle, so the doubt below starts on a quiet link.
    Thread.sleep(forTimeInterval: 0.2)
    return owned
}

/// What NetworkPathWatcher posts once the device's network settles.
func networkChanged(isSatisfied: Bool = true) -> Date {
    let at = Date()
    NotificationCenter.default.post(
        name: NetworkPathWatcher.pathDidChange,
        object: nil,
        userInfo: [NetworkPathWatcher.isSatisfiedKey: isSatisfied],
    )
    return at
}

print("link-switch: the host stops answering, then the network changes")
do {
    let host = Host()
    let owned = own(dialsReplacement: true)
    host.read { $0.clients[0].answer = .never }
    let changed = networkChanged()
    Thread.sleep(forTimeInterval: 2)
    check(host.read { $0.clients.count } == 1, "nothing is dialled in the first half of the reply limit")
    check(waitUntil(8) { owned.lostAt.value != nil }, "the link gives the old connection up")
    let lostAt = owned.lostAt.value ?? .distantFuture
    let lost = lostAt.timeIntervalSince(changed)
    print("        \(milliseconds(lost)) after the change")
    check(lost >= 4.9, "not before the reply limit, as before")
    let second = host.read { $0.clients.count == 2 ? $0.clients[1] : nil }
    check(second != nil, "a replacement was dialled meanwhile")
    check(
        host.read { _ in second?.isReady == true && second?.operations.isEmpty == true },
        "through, with no frame on it"
    )
    if let replacement = owned.replacement.value {
        check(true, "the owner takes it in its .lost handler")
        let replacementLost = Locked(false)
        replacement.activate { event in
            if case .lost = event {
                replacementLost.value = true
            }
        }
        let hello = request(replacement, .hello)
        let attach = request(replacement, .ping)
        check(
            waitUntil(3) { hello.value?.isSuccess == true && attach.value?.isSuccess == true },
            "a hello and a request pipelined behind it are answered over it",
        )
        if let answered = attach.value?.at {
            let after = answered.timeIntervalSince(lostAt)
            print("        answered \(milliseconds(after)) after the link gave up")
            check(after < 0.5, "with no backoff and no connect left to wait for")
        }
        check(
            host.read { _ in second?.operations.first } == iGhostVTOperation.hello.rawValue,
            "the hello is the first frame the host sees on it",
        )
        // The old connection answering now reaches no one.
        host.read { $0.clients[0].answer = .now }
        Thread.sleep(forTimeInterval: 0.3)
        check(owned.messages.value == 0, "nothing from the old connection surfaces")
        check(!replacementLost.value, "the replacement stays up")
        check(host.read { $0.clients.count } == 2, "no third connection")
        replacement.cancel()
    } else {
        check(false, "the owner takes it in its .lost handler")
    }
    host.stop()
}

print("link-switch: the host still answers when the network changes")
do {
    let host = Host()
    let owned = own(dialsReplacement: true)
    _ = networkChanged()
    Thread.sleep(forTimeInterval: 2)
    check(owned.lostAt.value == nil, "the link is kept")
    check(host.read { $0.clients.count } == 1, "nothing else is dialled")
    let ping = request(owned.link, .ping)
    check(waitUntil(2) { ping.value?.isSuccess == true }, "and it still carries requests")
    owned.link.cancel()
    host.stop()
}

print("link-switch: the host answers after a second, a new connection would be through at once")
do {
    let host = Host()
    let owned = own(dialsReplacement: true)
    host.read { $0.clients[0].answer = .after(1) }
    _ = networkChanged()
    Thread.sleep(forTimeInterval: 2)
    check(owned.lostAt.value == nil, "the link is kept")
    check(host.read { $0.clients.count } == 1, "nothing else is dialled")
    owned.link.cancel()
    host.stop()
}

print("link-switch: the host answers after 3.5 s, with a replacement through meanwhile")
do {
    let host = Host()
    let owned = own(dialsReplacement: true)
    host.read { $0.clients[0].answer = .after(3.5) }
    _ = networkChanged()
    Thread.sleep(forTimeInterval: 3)
    let second = host.read { $0.clients.count == 2 ? $0.clients[1] : nil }
    check(host.read { _ in second?.isReady } == true, "a replacement is dialled and through")
    Thread.sleep(forTimeInterval: 1.5)
    check(owned.lostAt.value == nil, "the link is kept: it answered within the reply limit")
    check(
        host.read { _ in second?.isClosed == true && second?.operations.isEmpty == true },
        "and the replacement closed unused"
    )
    owned.link.cancel()
    host.stop()
}

print("link-switch: heard after asking but never answered, then the network changes again")
do {
    let host = Host()
    let owned = own(dialsReplacement: true)
    host.read { $0.clients[0].answer = .never }
    _ = networkChanged()
    Thread.sleep(forTimeInterval: 0.5)
    host.read { $0.sendOutput(toClient: 0) }
    Thread.sleep(forTimeInterval: 0.5)
    let changedAgain = networkChanged()
    check(waitUntil(8) { owned.lostAt.value != nil }, "the second change asks again, and the link gives up")
    let lost = (owned.lostAt.value ?? .distantFuture).timeIntervalSince(changedAgain)
    print("        \(milliseconds(lost)) after the second change")
    check(lost >= 4.9 && lost < 8, "at the reply limit after it, as before")
    owned.replacement.value?.cancel()
    host.stop()
}

print("link-switch: a link whose owner takes no replacement")
do {
    let host = Host()
    let owned = own(dialsReplacement: false)
    host.read { $0.clients[0].answer = .never }
    let changed = networkChanged()
    check(waitUntil(8) { owned.lostAt.value != nil }, "the link gives the old connection up")
    let lost = (owned.lostAt.value ?? .distantFuture).timeIntervalSince(changed)
    print("        \(milliseconds(lost)) after the change")
    check(lost >= 4.9, "only after the 5 s reply limit, as before")
    check(host.read { $0.clients.count } == 1 && owned.replacement.value == nil, "having dialled nothing")
    host.stop()
}

print("link-switch: the connection closes while the link waits for an answer")
do {
    let host = Host()
    let owned = own(dialsReplacement: true)
    host.read { $0.clients[0].answer = .never }
    _ = networkChanged()
    Thread.sleep(forTimeInterval: 0.1)
    host.read { $0.clients[0].frames.close(reason: "dropped") }
    check(waitUntil(3) { owned.lostAt.value != nil }, "the link gives up at once")
    if let replacement = owned.replacement.value {
        check(true, "handing over a replacement dialled as it closed")
        replacement.activate { _ in }
        let hello = request(replacement, .hello)
        check(waitUntil(3) { hello.value?.isSuccess == true }, "which carries the next hello")
        replacement.cancel()
    } else {
        check(false, "handing over a replacement dialled as it closed")
    }
    host.stop()
}

print("link-switch: the network goes away")
do {
    let host = Host()
    let owned = own(dialsReplacement: true)
    _ = networkChanged(isSatisfied: false)
    check(waitUntil(1) { owned.lostAt.value != nil }, "the link gives up at once, as before")
    Thread.sleep(forTimeInterval: 0.3)
    check(owned.replacement.value == nil && host.read { $0.clients.count } == 1, "dialling nothing")
    host.stop()
}

// A tab relayed to a host it can now reach direct. The relay here is a
// second listener on the same host whose frames each take 30 ms, so a
// keystroke still on its way over it would land after a careless move.

// How soon a step of a move happens is up to the machine: a loaded runner is
// hundreds of milliseconds late at times. So a step that has to follow another
// waits until that one is seen, not for a delay, and these bound the wait.

/// For the attach to arrive over the direct connection: the transport gives
/// direct 3 s to be through and the old connection 3 s to confirm, and the
/// runner is given one.
let moveLimit: TimeInterval = 7
/// For what follows at once: short of the attach's 5 s, so that what only
/// running out of time brings about is not taken for it.
let promptly: TimeInterval = 3

/// Starts a tab on the relay — no direct address known yet — typing while
/// the session prints.
func relayedTab(_ host: SessionHost) -> (tab: Tab, isPrinting: Locked<Bool>) {
    LoopbackHost.endpoint = nil
    RelayConfigurationStore.current = relayConfiguration(to: host.relayEndpoint)
    let tab = Tab(sessionID: host.sessionID)
    tab.transport.connect(takingOver: false)
    precondition(waitUntil(moveLimit) { tab.isConnected }, "the tab connects over the relay")
    precondition(host.read { $0.holder?.isRelayed == true }, "through the relay")
    tab.startTyping()
    let isPrinting = keepPrinting(host)
    Thread.sleep(forTimeInterval: 0.3)
    return (tab, isPrinting)
}

/// Stops typing and printing, and checks every byte arrived once, in order.
func checkNothingLost(_ tab: Tab, _ host: SessionHost, isPrinting: Locked<Bool>) {
    tab.stopTyping()
    isPrinting.value = false
    let isTypedIn = waitUntil(promptly) { host.read { $0.input } == tab.typed.value }
    let isShown = waitUntil(promptly) { tab.shown.value == host.read { $0.output } }
    print("        \(tab.typed.value.count) bytes typed, \(host.read { $0.output.count }) printed")
    check(isTypedIn, "every keystroke reached the session once, in order")
    check(host.read { $0.refusedWrites } == 0, "none was refused for arriving after the session moved")
    check(isShown, "the tab shows every byte the session printed, once, in order")
    check(tab.states.value == [.connecting, .connected], "with no reconnect the tab would show")
}

/// Waits for the session to move, and checks that it went once the old
/// connection confirmed, not because some limit ran out.
@discardableResult
func checkMoves(_ host: SessionHost) -> Bool {
    let isMoved = waitUntil(moveLimit) { host.read { $0.holder?.isRelayed == false } }
    check(isMoved, "the session moves to the direct connection")
    let took = host.read { host in
        host.holder.flatMap { holder in host.attachedAt?.timeIntervalSince(holder.connectedAt) }
    }
    check(isMoved && took.map { $0 < promptly } == true, "soon after that is there")
    return isMoved
}

/// Waits for the tab's attach to be out on the direct connection of a host
/// that holds it, then for the tab to stop reading: the old connection's
/// output still shows, and the next of it stops the tab. A pause any sooner
/// would leave the old connection's confirmation unread, and the session
/// would rightly stay.
func pauseWithAttachOut(_ tab: Tab, _ host: SessionHost) -> Bool {
    guard waitUntil(moveLimit, { host.read { $0.isHoldingAttach } }) else { return false }
    tab.pauseAtNextOutput()
    return waitUntil(promptly) { tab.isPaused.value }
}

print("link-switch: a relayed tab moves direct when Bonjour finds the host")
do {
    let host = SessionHost(relayDelay: 0.03)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = host.directEndpoint
    let found = Date()
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    if checkMoves(host), let at = host.read({ $0.attachedAt }) {
        print("        attached direct \(milliseconds(at.timeIntervalSince(found))) after the host was found")
    }
    Thread.sleep(forTimeInterval: 0.3)
    checkNothingLost(tab, host, isPrinting: isPrinting)
    check(host.read { $0.clients.count } == 2, "over one direct connection")
    check(waitUntil(promptly) { host.read { $0.clients[0].isClosed } }, "and the relayed one is closed")
    check(
        !RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network),
        "direct counts as answering"
    )
    tab.transport.disconnect()
    host.stop()
}

print("link-switch: a relayed tab moves direct once the host answers after a network change")
do {
    let host = SessionHost(relayDelay: 0.03)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = host.directEndpoint
    let changed = Date()
    NotificationCenter.default.post(
        name: NetworkPathWatcher.pathDidChange,
        object: nil,
        userInfo: [NetworkPathWatcher.isSatisfiedKey: true, NetworkPathWatcher.isExpensiveKey: false],
    )
    if checkMoves(host), let at = host.read({ $0.attachedAt }) {
        print("        attached direct \(milliseconds(at.timeIntervalSince(changed))) after the change")
    }
    let (asked, dialled) = host.read { host in
        (
            host.clients[0].operations.contains(iGhostVTOperation.ping.rawValue),
            host.clients.count > 1 ? host.clients[1].connectedAt : nil
        )
    }
    check(
        asked && dialled.map { $0.timeIntervalSince(changed) >= 0.06 } == true,
        "direct dialled only after the relayed link's ping came back"
    )
    Thread.sleep(forTimeInterval: 0.3)
    checkNothingLost(tab, host, isPrinting: isPrinting)
    tab.transport.disconnect()
    host.stop()
}

print("link-switch: a relayed tab whose direct address never answers")
do {
    let host = SessionHost(relayDelay: 0.03)
    let silent = SilentListener()
    RemotePathMemory.noteDirectAnswered(to: LoopbackHost.paired!, on: RemotePathMemory.network)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = silent.endpoint
    let found = Date()
    func hostFound() {
        NotificationCenter.default.post(
            name: RemoteHostDirectory.hostsResolved,
            object: nil,
            userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
        )
    }
    hostFound()
    check(waitUntil(promptly) { silent.count == 1 }, "the tab tries direct")
    check(waitUntil(4) { silent.closedCount == 1 }, "and gives the try up")
    print("        after \(milliseconds(Date().timeIntervalSince(found)))")
    check(Date().timeIntervalSince(found) >= 2.9, "not before 3 s")
    check(host.read { $0.holder?.isRelayed == true && $0.clients.count == 1 }, "the session stays on the relay")
    check(
        !RemotePathMemory.relayLeads(to: LoopbackHost.paired!, on: RemotePathMemory.network),
        "with no mark against direct"
    )
    hostFound()
    NotificationCenter.default.post(
        name: NetworkPathWatcher.pathDidChange,
        object: nil,
        userInfo: [NetworkPathWatcher.isSatisfiedKey: true, NetworkPathWatcher.isExpensiveKey: false],
    )
    let elsewhere = SilentListener()
    LoopbackHost.endpoint = elsewhere.endpoint
    hostFound()
    Thread.sleep(forTimeInterval: 1)
    check(silent.count == 1 && elsewhere.count == 0, "nor another try within 30 s, at that address or another")
    elsewhere.stop()
    checkNothingLost(tab, host, isPrinting: isPrinting)
    tab.transport.disconnect()
    silent.stop()
    host.stop()
}

print("link-switch: a relayed tab under heavy output stays on the relay")
do {
    let host = SessionHost(relayDelay: 0.03)
    let (tab, isPrinting) = relayedTab(host)
    let isFlooding = keepPrinting(host, chunk: 16 * 1024, every: 0.001)
    check(waitUntil(moveLimit) { tab.shown.value.count > 256 * 1024 }, "the tab shows heavy output")
    LoopbackHost.endpoint = host.directEndpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    check(
        waitUntil(moveLimit) { host.read { $0.clients.count == 2 && $0.clients[1].isClosed } },
        "direct is through, and closed unused"
    )
    isFlooding.value = false
    check(host.read { $0.holder?.isRelayed == true }, "the session stays on the relay")
    checkNothingLost(tab, host, isPrinting: isPrinting)
    tab.transport.disconnect()
    host.stop()
}

print("link-switch: the foreground changes while the session moves")
do {
    let host = SessionHost(relayDelay: 0.03)
    let (tab, isPrinting) = relayedTab(host)
    host.read { $0.onRelayedList = { [weak host] in host?.setForeground("vim") } }
    LoopbackHost.endpoint = host.directEndpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    checkMoves(host)
    check(waitUntil(promptly) { tab.processNames.value.last == "vim" }, "and the tab learns what runs in it now")
    checkNothingLost(tab, host, isPrinting: isPrinting)
    tab.transport.disconnect()
    host.stop()
}

print("link-switch: keystrokes still queued for the host's daemon when the session moves")
do {
    let host = SessionHost(relayDelay: 0.03, relayDaemonLag: 0.3)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = host.directEndpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    checkMoves(host)
    Thread.sleep(forTimeInterval: 0.3)
    checkNothingLost(tab, host, isPrinting: isPrinting)
    tab.transport.disconnect()
    host.stop()
}

for failure in [SessionHost.DirectFailure.closesWhenThrough, .closesOnAttach] {
    print("link-switch: direct is through, then \(failure == .closesWhenThrough ? "closes before the attach" : "closes on the attach")")
    let host = SessionHost(relayDelay: 0.03, directFailure: failure)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = host.directEndpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    check(
        waitUntil(moveLimit) { host.read { $0.clients.count == 2 && $0.clients[1].isClosed } },
        "the direct connection is tried and closes"
    )
    if failure == .closesOnAttach {
        check(waitUntil(promptly) { host.read { $0.relayedAttachCount == 2 } }, "the session goes back to the relay")
    }
    Thread.sleep(forTimeInterval: 0.5)
    check(host.read { $0.holder?.isRelayed == true }, "the relay has the session")
    checkNothingLost(tab, host, isPrinting: isPrinting)
    tab.transport.disconnect()
    host.stop()
}

print("link-switch: direct never answers the attach, while the session prints")
do {
    // With the attach out, more is printed than the host keeps; the session
    // goes back once the attach's 5 s are over.
    let host = SessionHost(relayDelay: 0.03, continuationWindow: 64 * 1024, directFailure: .holdsAttach)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = host.directEndpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    check(waitUntil(moveLimit) { host.read { $0.isHoldingAttach } }, "the session starts moving")
    let printed = host.read { $0.output.count }
    let isFlooding = keepPrinting(host, chunk: 16 * 1024, every: 0.01)
    check(
        waitUntil(4) { host.read { $0.output.count } > printed + 2 * host.continuationWindow },
        "more than the host keeps is printed meanwhile"
    )
    isFlooding.value = false
    check(waitUntil(5 + promptly) { host.read { $0.relayedAttachCount == 2 } }, "the session goes back to the relay")
    checkNothingLost(tab, host, isPrinting: isPrinting)
    tab.transport.disconnect()
    host.stop()
}

print("link-switch: the tab stops reading while the session moves")
do {
    // Longer than the attach's 5 s twice over: a paused connection cannot
    // read the answer, which says nothing about the connection.
    let host = SessionHost(relayDelay: 0.03, directFailure: .holdsAttach)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = host.directEndpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    check(pauseWithAttachOut(tab, host), "the tab stops reading once its attach is out")
    host.answerAttach()
    Thread.sleep(forTimeInterval: 11)
    tab.transport.setReceivingPaused(false)
    check(host.read { $0.holder?.isRelayed == false }, "and stays there while the tab is paused")
    checkNothingLost(tab, host, isPrinting: isPrinting)
    tab.transport.disconnect()
    host.stop()
}

print("link-switch: the tab closes while it is paused mid-move")
do {
    // Nothing resumes a tab that is gone.
    let host = SessionHost(relayDelay: 0.03, directFailure: .holdsAttach)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = host.directEndpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    check(pauseWithAttachOut(tab, host), "the tab stops reading once its attach is out")
    host.answerAttach()
    tab.stopTyping()
    isPrinting.value = false
    // As TerminalTab.close does.
    tab.transport.closeSession()
    tab.transport.disconnect()
    let closeSession = iGhostVTOperation.closeSession.rawValue
    check(
        waitUntil(promptly) { host.read { $0.clients.contains { $0.operations.contains(closeSession) } } },
        "the close reaches the host",
    )
    check(
        waitUntil(promptly) { host.read { $0.clients.prefix(2).allSatisfy(\.isClosed) } },
        "and both connections of the move close"
    )
    host.stop()
}

for answer in ["before that", "after that", "never"] {
    // The host hears of it after what was typed, over the connection that
    // has the session by then; unheard, it would keep the session for a
    // device that has left until `RemoteAccess.reconnectGraceSeconds`.
    print("link-switch: the tab detaches while it is paused mid-move, its attach answered \(answer)")
    let host = SessionHost(relayDelay: 0.03, directFailure: .holdsAttach)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = host.directEndpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    check(pauseWithAttachOut(tab, host), "the tab stops reading once its attach is out")
    if answer == "before that" {
        host.answerAttach()
    }
    let typedBefore = tab.typed.value.count
    check(waitUntil(promptly) { tab.typed.value.count > typedBefore }, "more is typed, and waits for the move")
    tab.stopTyping()
    isPrinting.value = false
    tab.transport.disconnect()
    if answer == "after that" {
        Thread.sleep(forTimeInterval: 0.2)
        host.answerAttach()
    }
    // Unanswered, the session goes back to the relay after the attach's 5 s.
    let limit = answer == "never" ? 5 + promptly : promptly
    let detachSession = iGhostVTOperation.detachSession.rawValue
    check(
        waitUntil(limit) { host.read { $0.clients.contains { $0.operations.last == detachSession } } },
        "the detach reaches the host",
    )
    check(host.read { $0.holder == nil }, "from the connection that has the session, so it is free")
    check(host.read { $0.input } == tab.typed.value, "after every keystroke, once each and in order")
    check(waitUntil(promptly) { host.read { $0.clients.allSatisfy(\.isClosed) } }, "and both connections close")
    host.stop()
}

print("link-switch: a pause lands right behind the tab's detach mid-move")
do {
    let host = SessionHost(relayDelay: 0.03, directFailure: .holdsAttach)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = host.directEndpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    check(waitUntil(moveLimit) { host.read { $0.isHoldingAttach } }, "the tab's attach is out")
    tab.stopTyping()
    // Both from another thread while the transport is busy with output: the
    // detach ends the pause before the connection has even heard of it.
    let isEnded = Locked(false)
    tab.transport.onEvent = { [weak transport = tab.transport] event in
        guard case .received = event, !isEnded.value else { return }
        DispatchQueue.global().sync {
            transport?.disconnect()
            transport?.setReceivingPaused(true)
        }
        isEnded.value = true
    }
    check(waitUntil(promptly) { isEnded.value }, "the tab detaches, then stops reading")
    isPrinting.value = false
    host.answerAttach()
    let detachSession = iGhostVTOperation.detachSession.rawValue
    check(
        waitUntil(promptly) { host.read { $0.clients.contains { $0.operations.last == detachSession } } },
        "the detach follows the attach's answer, not its time limit",
    )
    host.stop()
}

for isPaused in [false, true] {
    // The end waits for the attach's 5 s. Going back to the relay then, the
    // tab would take the session from the one that has it by now: the host
    // gives a device what another connection of its own holds.
    print("link-switch: another tab opens the session of one that detached \(isPaused ? "while paused " : "")mid-move")
    let host = SessionHost(relayDelay: 0.03, directFailure: .holdsAttach)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = host.directEndpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    check(
        isPaused ? pauseWithAttachOut(tab, host) : waitUntil(moveLimit) { host.read { $0.isHoldingAttach } },
        "the tab's attach is out",
    )
    tab.stopTyping()
    tab.transport.disconnect()
    LoopbackHost.endpoint = nil
    let other = Tab(sessionID: host.sessionID)
    other.transport.connect(takingOver: false)
    check(waitUntil(promptly) { other.isConnected }, "the other tab has the session")
    check(
        waitUntil(5 + promptly) { host.read { $0.clients.prefix(2).allSatisfy(\.isClosed) } },
        "both connections of the first one close once the attach's time is over",
    )
    isPrinting.value = false
    let isShown = waitUntil(promptly) { other.shown.value == host.read { $0.output } }
    check(other.states.value == [.connecting, .connected] && isShown, "and the other tab keeps it, with all it prints")
    other.transport.disconnect()
    host.stop()
}

print("link-switch: the tab pauses on and off while the attach goes unanswered")
do {
    let host = SessionHost(relayDelay: 0.03, directFailure: .holdsAttach)
    let (tab, isPrinting) = relayedTab(host)
    LoopbackHost.endpoint = host.directEndpoint
    NotificationCenter.default.post(
        name: RemoteHostDirectory.hostsResolved,
        object: nil,
        userInfo: [RemoteHostDirectory.hostIDsKey: Set([hostID])],
    )
    check(waitUntil(moveLimit) { host.read { $0.isHoldingAttach } }, "the session starts moving")
    let moving = Date()
    let isFlapping = Locked(true)
    let paused = Locked<TimeInterval>(0)
    Thread.detachNewThread {
        // 0.2 s of every second.
        while isFlapping.value {
            Thread.sleep(forTimeInterval: 0.8)
            let start = Date()
            tab.transport.setReceivingPaused(true)
            Thread.sleep(forTimeInterval: 0.2)
            tab.transport.setReceivingPaused(false)
            paused.mutate { $0 += Date().timeIntervalSince(start) }
        }
    }
    // Typed with the attach out, so held until the session is back: after
    // the attach's 5 s, not counting the time paused. Were each pause to
    // start the 5 s again, not while the pausing goes on.
    let typedBefore = tab.typed.value.count
    _ = waitUntil(promptly) { tab.typed.value.count > typedBefore }
    let typed = tab.typed.value.count
    let isBack = waitUntil(20) { host.read { $0.input.count } >= typed }
    let took = Date().timeIntervalSince(moving)
    print("        held input through after \(milliseconds(took)), \(milliseconds(paused.value)) of it paused")
    check(isBack, "the session is back on the relay while the tab still pauses, its input through")
    check(took - paused.value < 5 + promptly, "once the attach's time is over")
    isFlapping.value = false
    checkNothingLost(tab, host, isPrinting: isPrinting)
    tab.transport.disconnect()
    host.stop()
}

runShellListCases()
runStrayAttachCases()
runPathRaceCases()
runSpareCases()

try? FileManager.default.removeItem(at: PairedRemoteHostStore.directory)

if failures == 0 {
    print("link-switch: all passed")
} else {
    print("link-switch: \(failures) failed")
    exit(1)
}
