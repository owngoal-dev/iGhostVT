import Dispatch
import Foundation
import GhosttyTerminal

// A tab's TerminalSessionStore over transports that only say what they are
// told to: which of them it listens to once a reconnect has replaced one, and
// what a takeover comes to when its connection is lost before the host
// answers.

var failures = 0

@MainActor
func check(_ condition: Bool, _ description: String) {
    if condition {
        print("  ok   \(description)")
    } else {
        failures += 1
        print("  FAIL \(description)")
    }
}

@MainActor
func waitUntil(_ timeout: TimeInterval, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
}

final class ScriptedTransport: TerminalTransport, @unchecked Sendable {
    var onEvent: (@Sendable (TerminalTransportEvent) -> Void)?
    let endpointDescription = "scripted"
    var canReconnectInPlace = false
    private(set) var connectCount = 0
    private(set) var takesOver = false
    private(set) var flushCount = 0
    private var held: [String] = []
    private var isConnected = false
    private let queue = DispatchQueue(label: "session-store.transport")

    /// What has reached the host.
    var sent: [String] {
        queue.sync { held }
    }

    func connect(takingOver: Bool) {
        connectCount += 1
        takesOver = takingOver
        report(.connecting)
    }

    /// From the transport's queue, as the real one does; returns once the
    /// store's handler has run there, its hop to the main actor still to come.
    func report(_ state: TerminalTransportState) {
        queue.sync {
            isConnected = state == .connected
            onEvent?(.state(state))
        }
    }

    func output(_ text: String) {
        queue.sync { onEvent?(.received(Data(text.utf8), replay: false)) }
    }

    func send(_ data: Data) {
        queue.async { if self.isConnected { self.held.append(String(decoding: data, as: UTF8.self)) } }
    }

    func flush(_ completion: @escaping @Sendable () -> Void) {
        queue.async {
            self.flushCount += 1
            completion()
        }
    }

    func updateViewport(columns _: Int, rows _: Int) {}
    func setSessionAttributes(_: [String: String]) {}
    func setReceivingPaused(_: Bool) {}
    func disconnect() {
        queue.async { self.isConnected = false }
    }
}

/// A remote tab, and every transport its store has made.
@MainActor
final class RemoteTab {
    /// Past the longest wait before a second attempt, 2 s and a fifth.
    static let attemptLimit: TimeInterval = 3

    private(set) var transports: [ScriptedTransport] = []
    private(set) lazy var store = TerminalSessionStore { [unowned self] in
        let transport = ScriptedTransport()
        transports.append(transport)
        return transport
    }

    init() {
        store.reconnectsPatiently = true
        store.session.reportViewport()
        store.noteSceneActive()
    }

    func waitForTransports(_ count: Int) async {
        let isMade = await waitUntil(Self.attemptLimit) { self.transports.count == count && self.store.status == .connecting }
        precondition(isMade, "transport \(count) is asked to connect")
    }

    func waitForStatus(_ status: TerminalSessionStore.Status) async -> Bool {
        await waitUntil(1) { self.store.status == status }
    }

    /// Its first connection lost, the second attempt under way.
    static func reconnecting() async -> RemoteTab {
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        tab.transports[0].report(.connected)
        let isConnected = await tab.waitForStatus(.connected)
        precondition(isConnected, "the tab connects")
        tab.transports[0].report(.interrupted(reason: "lost"))
        await tab.waitForTransports(2)
        return tab
    }
}

@MainActor
func runReplacedTransportCases() async {
    print("session-store: an attempt fails just as the network changes")
    do {
        let tab = await RemoteTab.reconnecting()
        // In one turn of the main actor: the failure is heard behind the hook.
        tab.transports[1].report(.disconnected(reason: "failed"))
        tab.store.reconnectNow()
        await tab.waitForTransports(3)
        tab.transports[2].report(.connected)
        await check(tab.waitForStatus(.connected), "the attempt the change starts connects")
        let isReplaced = await waitUntil(RemoteTab.attemptLimit) { tab.transports.count > 3 }
        check(!isReplaced && tab.store.status == .connected, "and the tab stays on it")
    }

    print("session-store: a replaced attempt fails once the next is connected")
    do {
        let tab = await RemoteTab.reconnecting()
        let replaced = tab.transports[1]
        tab.store.reconnectNow()
        await tab.waitForTransports(3)
        tab.transports[2].report(.connected)
        await check(tab.waitForStatus(.connected), "the next connects")
        replaced.report(.disconnected(reason: "failed"))
        let isDisturbed = await waitUntil(0.3) { tab.store.status != .connected }
        check(!isDisturbed, "and the tab shows no failure")
    }

    print("session-store: a lost connection reattaches in place")
    do {
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        let transport = tab.transports[0]
        transport.report(.connected)
        await check(tab.waitForStatus(.connected), "the tab connects")
        transport.canReconnectInPlace = true
        transport.report(.interrupted(reason: "lost"))
        await check(waitUntil(1) { transport.connectCount == 2 }, "the same transport is asked again")
        await check(tab.waitForStatus(.connecting), "the tab hears it connecting")
        transport.report(.connected)
        await check(tab.waitForStatus(.connected), "and connected")
        transport.canReconnectInPlace = false
        transport.report(.interrupted(reason: "lost"))
        await check(waitUntil(RemoteTab.attemptLimit) { tab.transports.count == 2 }, "and lost again, for the next to replace it")
    }

    print("session-store: the attempt under way fails")
    do {
        let tab = await RemoteTab.reconnecting()
        tab.transports[1].report(.disconnected(reason: "failed"))
        await check(waitUntil(RemoteTab.attemptLimit) { tab.transports.count == 3 }, "the tab tries again")
    }
}

@MainActor
func runTakeoverCases() async {
    for loss in [TerminalTransportState.disconnected(reason: "lost"), .interrupted(reason: "lost")] {
        print("session-store: a takeover's connection is lost before the host answers, \(loss)")
        let tab = await RemoteTab.reconnecting()
        tab.transports[1].report(.heldElsewhere(holder: "another device"))
        _ = await tab.waitForStatus(.elsewhere("another device"))
        tab.store.takeOver()
        await tab.waitForTransports(3)
        check(tab.transports[2].takesOver, "the tab asks to take over")
        tab.transports[2].report(loss)
        if case .disconnected = loss {
            // A first attempt that fails waits for the network or the user.
            _ = await tab.waitForStatus(.failed("lost"))
            tab.store.reconnectNow()
        }
        await tab.waitForTransports(4)
        check(tab.transports[3].takesOver, "and still does as it tries again")
        tab.transports[3].report(.connected)
        _ = await tab.waitForStatus(.connected)
        tab.transports[3].report(.interrupted(reason: "lost"))
        await tab.waitForTransports(5)
        check(!tab.transports[4].takesOver, "but not once it has had the session")
    }

    print("session-store: a takeover the host refuses")
    do {
        let tab = await RemoteTab.reconnecting()
        tab.store.takeOver()
        await tab.waitForTransports(3)
        tab.transports[2].report(.heldElsewhere(holder: "another device"))
        _ = await tab.waitForStatus(.elsewhere("another device"))
        tab.store.connect()
        await tab.waitForTransports(4)
        check(!tab.transports[3].takesOver, "is not asked for again by itself")
    }
}

@MainActor
func runOutputCases() async {
    print("session-store: whether there is anything in the terminal")
    let tab = RemoteTab()
    await tab.waitForTransports(1)
    tab.transports[0].report(.connected)
    _ = await tab.waitForStatus(.connected)
    check(!tab.store.hasOutput, "nothing before the shell has sent any")
    tab.transports[0].output("%")
    await check(waitUntil(1) { tab.store.hasOutput }, "something once it has")
    tab.transports[0].report(.interrupted(reason: "lost"))
    await tab.waitForTransports(2)
    tab.transports[1].report(.connected)
    _ = await tab.waitForStatus(.connected)
    check(tab.store.hasOutput, "and still on the next connection")
}

@MainActor
func runClipboardCases() async {
    let answer = "\u{1b}]52;c;\u{1b}\\"
    func tab(asks: Bool) async -> RemoteTab {
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        tab.transports[0].report(.connected)
        _ = await tab.waitForStatus(.connected)
        if asks {
            tab.store.noteClipboardRead()
        }
        return tab
    }
    func seconds(_ work: () -> Void) -> TimeInterval {
        let start = Date()
        work()
        return Date().timeIntervalSince(start)
    }

    print("session-store: a tab goes while its program waits for the clipboard")
    do {
        let tab = await tab(asks: true)
        let session = tab.store.session
        // The terminal answers from its own thread, while the main one waits.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { session.send(answer) }
        let took = seconds { tab.store.deliverClipboardAnswers(until: Date(timeIntervalSinceNow: 1)) }
        tab.store.disconnect()
        check(tab.transports[0].sent == [answer], "the answer is sent first")
        check(tab.transports[0].flushCount == 1 && took < 0.5, "and has arrived, with no longer a wait than that")
    }
    do {
        let tab = await tab(asks: true)
        tab.store.session.send(answer)
        let took = seconds { tab.store.deliverClipboardAnswers(until: Date(timeIntervalSinceNow: 1)) }
        check(tab.transports[0].flushCount == 1 && took < 0.5, "one just answered is seen through as well")
    }
    do {
        let tab = await tab(asks: true)
        tab.store.session.send("x")
        let took = seconds { tab.store.deliverClipboardAnswers(until: Date(timeIntervalSinceNow: 0.2)) }
        check(took >= 0.2 && took < 0.5, "a key is no answer, and there is an end to the wait")
    }
    do {
        let tab = await tab(asks: false)
        let took = seconds { tab.store.deliverClipboardAnswers(until: Date(timeIntervalSinceNow: 1)) }
        check(tab.transports[0].flushCount == 0 && took < 0.05, "a tab nobody asked in does not wait")
    }
}

@MainActor
func runEarlyTypingCases() async {
    print("session-store: typed before the tab has its session")
    do {
        let tab = RemoteTab()
        tab.store.session.send("l")
        await tab.waitForTransports(1)
        tab.store.session.send("s")
        check(tab.transports[0].sent.isEmpty, "nothing is sent ahead of the session")
        tab.transports[0].report(.connected)
        tab.store.session.send("\r")
        _ = await tab.waitForStatus(.connected)
        check(tab.transports[0].sent.joined() == "ls\r", "all of it arrives, in order and once")
        tab.transports[0].report(.interrupted(reason: "lost"))
        tab.store.session.send("x")
        await tab.waitForTransports(2)
        tab.transports[1].report(.connected)
        _ = await tab.waitForStatus(.connected)
        check(tab.transports[1].sent.isEmpty, "what is typed over a lost connection is not kept")
    }
    for refusal in [TerminalTransportState.heldElsewhere(holder: "another device"), .disconnected(reason: "failed")] {
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        tab.store.session.send("x")
        tab.transports[0].report(refusal)
        tab.store.takeOver()
        await tab.waitForTransports(2)
        tab.transports[1].report(.connected)
        _ = await tab.waitForStatus(.connected)
        check(tab.transports[1].sent.isEmpty, "nor is it once the session was refused, \(refusal)")
    }
}

Task { @MainActor in
    await runEarlyTypingCases()
    await runOutputCases()
    await runClipboardCases()
    await runReplacedTransportCases()
    await runTakeoverCases()
    print(failures == 0 ? "session-store: all passed" : "session-store: \(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

dispatchMain()
