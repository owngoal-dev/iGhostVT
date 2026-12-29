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

    func output(_ text: String, replay: Bool = false) {
        queue.sync { onEvent?(.received(Data(text.utf8), replay: replay)) }
    }

    func emit(_ event: TerminalTransportEvent) {
        queue.sync { onEvent?(event) }
    }

    func clearSent() {
        queue.sync { held.removeAll() }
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

@MainActor
func runThemeSyncCases() async {
    let dark = String(decoding: ThemeReportMode.report(isDark: true), as: UTF8.self)
    let light = String(decoding: ThemeReportMode.report(isDark: false), as: UTF8.self)

    print("session-store: mode 2031 enabled live in a fresh session")
    do {
        AppearancePreference.isDark = false
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        let transport = tab.transports[0]
        transport.report(.connected)
        transport.emit(.sessionResumed(false))
        transport.emit(.processName("claude", isShell: false))
        _ = await tab.waitForStatus(.connected)
        transport.output("\u{1b}[?2031h")
        let arrived = await waitUntil(1) { transport.sent.contains(light) }
        check(arrived, "turning mode 2031 on live sends the local light scheme")
    }

    print("session-store: switching to a tab force-syncs a running mode-2031 program")
    do {
        AppearancePreference.isDark = false
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        let transport = tab.transports[0]
        transport.report(.connected)
        transport.emit(.sessionResumed(true))
        transport.emit(.processName("claude", isShell: false))
        transport.output("\u{1b}[?2031h", replay: true)
        transport.emit(.attachSettled)
        _ = await tab.waitForStatus(.connected)
        _ = await waitUntil(1) { transport.sent.contains(light) }
        transport.clearSent()

        // Switching to the tab forces a fresh report even when local polarity did not change,
        // so a remote program whose theme drifted snaps back to the local client's colors.
        tab.store.isFrontTab = true
        let forced = await waitUntil(1) { transport.sent.contains(light) }
        check(forced, "activating a tab with a running mode-2031 program force-syncs the local scheme")

        // Flipping local appearance and switching back sends the new scheme.
        tab.store.isFrontTab = false
        AppearancePreference.isDark = true
        transport.clearSent()
        tab.store.isFrontTab = true
        let flipped = await waitUntil(1) { transport.sent.contains(dark) }
        check(flipped, "re-entering the tab after switching to dark sends dark")
    }

    print("session-store: shell prompt guard prevents spamming mode 2031 reports")
    do {
        AppearancePreference.isDark = false
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        let transport = tab.transports[0]
        transport.report(.connected)
        transport.emit(.sessionResumed(true))
        transport.emit(.processName("zsh", isShell: true))
        transport.output("\u{1b}[?2031h", replay: true)
        transport.emit(.attachSettled)
        _ = await tab.waitForStatus(.connected)
        _ = await waitUntil(1) { transport.sent.contains(light) }
        transport.clearSent()

        tab.store.isFrontTab = true
        let spammed = await waitUntil(0.2) { !transport.sent.isEmpty }
        check(!spammed, "tab switch at an idle shell does not repeat an unchanged report")

        tab.store.isFrontTab = false
        AppearancePreference.isDark = true
        tab.store.isFrontTab = true
        let updated = await waitUntil(1) { transport.sent.contains(dark) }
        check(updated, "tab switch at a shell still delivers a changed polarity")
    }

    print("session-store: programs without mode 2031 never receive theme reports")
    do {
        AppearancePreference.isDark = false
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        let transport = tab.transports[0]
        transport.report(.connected)
        transport.emit(.sessionResumed(true))
        transport.emit(.processName("vim", isShell: false))
        transport.emit(.attachSettled)
        _ = await tab.waitForStatus(.connected)
        tab.store.isFrontTab = true
        let leaked = await waitUntil(0.2) { !transport.sent.isEmpty }
        check(!leaked, "no CSI ?997 report is ever sent when mode 2031 is off")
    }

    print("session-store: custom local theme polarity and Ghostty report rewriting")
    do {
        AppearancePreference.isDark = false
        let tab = RemoteTab()
        var customDark = true
        tab.store.terminalIsDark = { customDark }
        await tab.waitForTransports(1)
        let transport = tab.transports[0]
        transport.report(.connected)
        transport.emit(.sessionResumed(false))
        transport.emit(.processName("claude", isShell: false))
        _ = await tab.waitForStatus(.connected)
        transport.output("\u{1b}[?2031h")
        let initial = await waitUntil(1) { transport.sent == [dark] }
        check(initial, "live mode 2031 uses custom local theme polarity even in light OS mode")
        transport.clearSent()

        // Ghostty emits an OS-level light report (or a stale config-reload light report during dark mode);
        // TransportRelay rewrites it immediately to the tab's resolved local polarity on the wire.
        tab.store.session.send(light)
        let rewritten = await waitUntil(1) { transport.sent == [dark] }
        check(rewritten, "mismatched terminal-emitted report is rewritten to the local theme polarity immediately")
        tab.store.syncThemeReport()
        let extra = await waitUntil(0.2) { transport.sent.count > 1 }
        check(!extra, "non-forced sync does not duplicate after rewritten report already matched")
        transport.clearSent()

        // When Ghostty's own report already matches the local theme polarity, non-forced sync does not duplicate it.
        customDark = false
        tab.store.refreshDesiredTheme()
        tab.store.session.send(light)
        _ = await waitUntil(1) { transport.sent == [light] }
        tab.store.syncThemeReport()
        let duplicated = await waitUntil(0.2) { transport.sent.count > 1 }
        check(!duplicated, "syncThemeReport skips duplicating a matching report already sent by Ghostty")
    }

    print("session-store: restarting a mode-2031 program resends even before processName updates")
    do {
        AppearancePreference.isDark = false
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        let transport = tab.transports[0]
        transport.report(.connected)
        transport.emit(.sessionResumed(false))
        transport.emit(.processName("zsh", isShell: true))
        _ = await tab.waitForStatus(.connected)

        transport.output("\u{1b}[?2031h")
        let first = await waitUntil(1) { transport.sent == [light] }
        check(first, "first launch of a mode-2031 program receives the local scheme while shell flag is still true")
        transport.clearSent()

        transport.output("\u{1b}[?2031l")
        transport.output("\u{1b}[?2031h")
        let second = await waitUntil(1) { transport.sent == [light] }
        check(second, "re-enabling mode 2031 in separate chunks resends the local scheme immediately")
        transport.clearSent()

        transport.output("\u{1b}[?2031l\u{1b}[?2031h")
        let combined = await waitUntil(1) { transport.sent == [light] }
        check(combined, "re-enabling mode 2031 in the same chunk also resends while shell flag is still true")
    }

    print("session-store: replaced transport disconnecting does not break theme sync on the live transport")
    do {
        AppearancePreference.isDark = false
        let tab = await RemoteTab.reconnecting()
        let replaced = tab.transports[1]
        tab.store.reconnectNow()
        await tab.waitForTransports(3)
        let active = tab.transports[2]
        active.report(.connected)
        active.emit(.sessionResumed(false))
        active.emit(.processName("claude", isShell: false))
        _ = await tab.waitForStatus(.connected)

        // Late failure from the replaced transport must not mark the active relay disconnected.
        replaced.report(.disconnected(reason: "late failure"))
        active.output("\u{1b}[?2031h")
        let arrived = await waitUntil(1) { active.sent == [light] }
        check(arrived, "active transport still sends mode 2031 reports after replaced transport disconnects")
    }

    print("session-store: crashed TUI leaving mode 2031 on does not inject into unrelated programs")
    do {
        AppearancePreference.isDark = false
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        let transport = tab.transports[0]
        transport.report(.connected)
        transport.emit(.sessionResumed(false))
        transport.emit(.processName("claude", isShell: false))
        _ = await tab.waitForStatus(.connected)

        // TUI enables mode 2031, then exits without sending ?2031l (foreground returns to shell).
        transport.output("\u{1b}[?2031h")
        _ = await waitUntil(1) { transport.sent == [light] }
        transport.clearSent()

        transport.emit(.processName("zsh", isShell: true))
        transport.emit(.processName("cat", isShell: false))
        tab.store.isFrontTab = true
        let leaked = await waitUntil(0.2) { !transport.sent.isEmpty }
        check(!leaked, "unrelated program started after a crashed mode-2031 TUI receives no forced report on tab switch")

        // Relaunching a mode-2031 TUI sends a repeated ?2031h and immediately resyncs.
        tab.store.isFrontTab = false
        transport.emit(.processName("claude", isShell: false))
        transport.output("\u{1b}[?2031h")
        let resynced = await waitUntil(1) { transport.sent == [light] }
        check(resynced, "relaunched mode-2031 TUI syncs immediately even when prior TUI never sent ?2031l")
        transport.clearSent()

        tab.store.isFrontTab = true
        let forcedAgain = await waitUntil(1) { transport.sent == [light] }
        check(forcedAgain, "tab switch resumes force-syncing once a fresh ?2031h is seen")
    }

    print("session-store: rebuilt replay at a shell prompt does not re-enable forced reports for unrelated programs")
    do {
        AppearancePreference.isDark = false
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        let transport = tab.transports[0]
        transport.report(.connected)
        transport.emit(.sessionResumed(true))
        // Daemon emits processName before replay preamble restores tracked DEC mode 2031.
        transport.emit(.processName("zsh", isShell: true))
        transport.output("\u{1b}[?2031h", replay: true)
        transport.emit(.attachSettled)
        _ = await tab.waitForStatus(.connected)
        let attachReport = await waitUntil(1) { transport.sent == [light] }
        check(attachReport, "rebuilt replay still sends the initial attach report")
        transport.clearSent()

        // Starting an unrelated program afterwards must not receive forced reports on tab switch.
        transport.emit(.processName("cat", isShell: false))
        tab.store.isFrontTab = true
        let leaked = await waitUntil(0.2) { !transport.sent.isEmpty }
        check(!leaked, "unrelated program started after rebuilt replay receives no forced report on tab switch")
    }

    print("session-store: background app-switcher snapshot theme reports are suppressed")
    do {
        AppearancePreference.isDark = false
        let tab = RemoteTab()
        await tab.waitForTransports(1)
        let transport = tab.transports[0]
        transport.report(.connected)
        transport.emit(.sessionResumed(false))
        transport.emit(.processName("claude", isShell: false))
        _ = await tab.waitForStatus(.connected)
        transport.output("\u{1b}[?2031h")
        _ = await waitUntil(1) { transport.sent == [light] }
        transport.clearSent()

        // While backgrounded, UIKit snapshot trait flips cause libghostty to emit fake dark & light reports.
        tab.store.setSuppressingTerminalThemeReports(true)
        tab.store.session.send(dark)
        tab.store.session.send(light)
        let leaked = await waitUntil(0.2) { !transport.sent.isEmpty }
        check(!leaked, "terminal-emitted CSI ?997 reports are dropped while backgrounded")

        // Ordinary non-report bytes still pass through cleanly.
        tab.store.session.send("x")
        let keyArrived = await waitUntil(1) { transport.sent == ["x"] }
        check(keyArrived, "non-report input is unaffected by background theme-report suppression")
        transport.clearSent()

        // Returning to foreground restores reporting and force-syncs the authoritative local polarity once.
        tab.store.setSuppressingTerminalThemeReports(false)
        tab.store.syncThemeReport(force: true)
        let synced = await waitUntil(1) { transport.sent == [light] }
        check(synced, "returning to foreground sends the authoritative local polarity once")
    }
}

Task { @MainActor in
    await runEarlyTypingCases()
    await runOutputCases()
    await runClipboardCases()
    await runReplacedTransportCases()
    await runTakeoverCases()
    await runThemeSyncCases()
    print(failures == 0 ? "session-store: all passed" : "session-store: \(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

dispatchMain()
