import Foundation
import Network
@preconcurrency import XPC

// remote-lab latency --state DIR --version X.Y.Z
//                    (--direct HOST:PORT | --service NAME | --relay FILE [--via HOST:PORT])
//                    [--measure LIST] [--rtt MS] [--runs N] [--tabs N] [--keys N]
//                    [--cut S] [--session SID] [--pipeline 0|1] [--compress 0|1]
//
// What a person waits for on one path to the host, each timed `--runs`
// times (default 10) on fresh links made as the 1.7 app makes them — TLS
// with the host id as SNI, then the hello with the device's proof:
//
//   connect   TCP, TLS and the hello, until the host answers it
//   tab       a new tab: after the hello's answer, `openSession` for the
//             login shell, until the shell's first output
//   reattach  `attachSession` on a shell holding 1000 lines, sent right
//             behind the hello as the app does, until the reply that
//             carries its replay; each link is then dropped, as a lost
//             one is, and the next takes the session back
//   tabs      `--tabs` new tabs at once (default 10), a link each: when
//             the first, the median and the last showed its shell
//   echo      `--keys` keystrokes into `cat` (default 40), one at a time,
//             each until the terminal echoes it
//   recover   alone, `--runs` default 1: keys every 0.2 s while the path
//             delivers nothing for `--cut` seconds (default 6; 6 and 60 are
//             `netem-proxy.py`'s `flapping` and `deadzone` blackouts): from
//             the path's return until a key echoes — on the same link, or
//             on a new one that takes the session back once the heartbeat
//             gave the old one up (as the app's does, after
//             `RemoteAccess.linkReplyLimit`), dialled again 0.5 s after
//             each attempt that fails
//
// `--measure` takes a comma list (default `connect,tab,reattach,tabs,echo`).
// `--rtt MS` puts `Shaper` in front of the path to add that round trip;
// `recover` always goes through it. `--session SID` times reattach on that
// session, detached after the last run, instead of a shell of its own.
// `--pipeline 0` attaches only after the hello's answer; `--compress 0`
// does not offer compression. Every measure ends with a `SUMMARY` line;
// sessions it opens it closes, none sooner than `adoptionGrace`.

private func milliseconds(_ start: DispatchTime, _ end: DispatchTime = .now()) -> Double {
    (Double(end.uptimeNanoseconds) - Double(start.uptimeNanoseconds)) / 1_000_000
}

/// p50 and p95 of `values`, in ms.
private func spread(_ values: [Double]) -> String {
    guard !values.isEmpty else { return "none" }
    let sorted = values.sorted()
    let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    return String(format: "p50 %.1f p95 %.1f", sorted[sorted.count / 2], p95)
}

/// The path named on the command line.
private let path: (name: String, target: NWEndpoint, isRelayed: Bool) = {
    if let service = options["service"] {
        return ("service", .service(name: service, type: RemoteAccess.serviceType, domain: "local.", interface: nil), false)
    }
    if let direct = options["direct"] {
        return ("direct", endpoint(direct), false)
    }
    guard options["relay"] != nil else { fail("one of --direct, --service or --relay is required") }
    return ("relay", relayConfiguration().endpoint, true)
}()

/// A host Mac's app shows every session a device opens in a tab of its own,
/// and such a tab whose session ended before it attached opens a fresh
/// shell in its place: no session here is closed sooner than this.
private let adoptionGrace: TimeInterval = 2

private let roundTrip = Double(options["rtt"] ?? "0") ?? 0
private let compress = options["compress"] != "0"
private let pipeline = options["pipeline"] != "0"
private nonisolated(unsafe) var shaper: Shaper?

/// What the client dials: the path, or the shaper in front of it.
private var dialled: NWEndpoint {
    shaper?.endpoint ?? path.target
}

private var label: String {
    String(format: "path=%@ rtt=%g", path.name, roundTrip)
}

// MARK: - A timed link

/// A request's answer, and when it came.
private final class Answer: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private(set) var reply: xpc_object_t?
    private(set) var at = DispatchTime.now()

    func set(_ reply: xpc_object_t) {
        self.reply = reply
        at = .now()
        done.signal()
    }

    /// The answer when it is a success, or nil.
    func success(within timeout: TimeInterval) -> xpc_object_t? {
        guard done.wait(timeout: .now() + timeout) == .success, let reply, code(of: reply) == .success else { return nil }
        return reply
    }

    /// Why it is not a success.
    var failure: String {
        guard let reply else { return "unanswered" }
        guard let answer = code(of: reply) else { return "the link closed" }
        if answer == .unsupportedVersion {
            let theirs = xpc_dictionary_get_string(reply, iGhostVTWireKey.appVersion).map { String(cString: $0) } ?? "?"
            return "the host runs \(theirs); pass --version"
        }
        return "\(answer)"
    }
}

/// What the host prints on one link, and the moment a waited-for string
/// first shows in it — noted as the bytes land, not when a waiter wakes.
private final class OutputWatch: @unchecked Sendable {
    private let lock = NSLock()
    private let changed = DispatchSemaphore(value: 0)
    private var text = Data()
    private var arrivals: [DispatchTime] = []
    private var needle: Data?
    private var needleFrom = 0
    private var foundAt: DispatchTime?

    func received(_ bytes: Data) {
        let now = DispatchTime.now()
        lock.withLock {
            text.append(bytes)
            arrivals.append(now)
            if let needle, foundAt == nil, text[needleFrom...].range(of: needle) != nil {
                foundAt = now
            }
        }
        changed.signal()
    }

    /// Notes when `needle` next shows in what arrives from now on.
    func expect(_ needle: String) {
        lock.withLock {
            self.needle = Data(needle.utf8)
            needleFrom = text.count
            foundAt = nil
        }
    }

    func found(within timeout: TimeInterval) -> DispatchTime? {
        wait(timeout) { foundAt }
    }

    /// When the first output after `moment` arrived.
    func arrival(after moment: DispatchTime, within timeout: TimeInterval) -> DispatchTime? {
        wait(timeout) { arrivals.first { $0 > moment } }
    }

    private func wait(_ timeout: TimeInterval, _ value: () -> DispatchTime?) -> DispatchTime? {
        let deadline = DispatchTime.now() + timeout
        while true {
            if let at = lock.withLock(value) {
                return at
            }
            if changed.wait(timeout: deadline) == .timedOut {
                return lock.withLock(value)
            }
        }
    }
}

/// One link, timed from the moment it is dialled, with its output watched
/// (one session per link, so every output event is that session's).
private final class TimedLink {
    let device: LabDevice
    let link: LabLink
    let start: DispatchTime
    let output = OutputWatch()
    private(set) var ready = 0.0
    private(set) var hello = 0.0

    private init(device: LabDevice, link: LabLink, start: DispatchTime) {
        self.device = device
        self.link = link
        self.start = start
    }

    /// TLS up, or nil — the attempt closed — after `timeout`.
    static func open(_ device: LabDevice, start: DispatchTime = .now(), timeout: TimeInterval = 20) -> TimedLink? {
        let key = RemoteTLS.Key(identity: Data(device.deviceID.utf8), secret: device.deviceKey)
        let link = LabLink(to: dialled, hostID: device.hostID, key: key, isRelayed: path.isRelayed)
        link.frames.acceptsCompressedInput = compress
        let timed = TimedLink(device: device, link: link, start: start)
        link.onEvent = { [output = timed.output] event in
            if xpc_dictionary_get_uint64(event, iGhostVTWireKey.event) == iGhostVTEvent.output.rawValue,
               let bytes = data(iGhostVTWireKey.data, in: event)
            {
                output.received(bytes)
            }
        }
        guard link.open(timeout: timeout) else {
            link.close()
            return nil
        }
        timed.ready = milliseconds(start)
        return timed
    }

    /// TLS and the hello answered, or nil.
    static func connect(_ device: LabDevice, start: DispatchTime = .now()) -> TimedLink? {
        guard let timed = open(device, start: start) else {
            say("TLS did not come up")
            return nil
        }
        let answer = timed.sendHello()
        guard timed.helloAnswered(answer) else {
            timed.close()
            return nil
        }
        return timed
    }

    /// The hello as `RemoteDaemonLink` sends it.
    func sendHello() -> Answer {
        let hello = message(.hello)
        if let exporter = RemoteTLS.exporterSecret(of: link.frames.connection) {
            xpc_dictionary_set_string(hello, iGhostVTWireKey.deviceID, device.deviceID)
            xpc_dictionary_set_string(hello, iGhostVTWireKey.deviceName, "Remote Lab")
            xpc_dictionary_set_string(hello, iGhostVTWireKey.appVersion, wireVersion)
            xpc_dictionary_set_uint64(hello, iGhostVTWireKey.received, 0)
            if compress {
                RemoteFrameCompression.offer(in: hello)
            }
            setData(
                RemoteDeviceProof.make(key: device.deviceKey, exporterSecret: exporter, deviceID: device.deviceID),
                iGhostVTWireKey.confirmation,
                in: hello,
            )
        }
        return ask(hello)
    }

    /// Waits for the hello's answer and notes when it came.
    func helloAnswered(_ answer: Answer) -> Bool {
        guard answer.success(within: 20) != nil else {
            say("hello: \(answer.failure)")
            return false
        }
        hello = milliseconds(start, answer.at)
        return true
    }

    func ask(_ request: xpc_object_t) -> Answer {
        let answer = Answer()
        link.send(request) { answer.set($0) }
        return answer
    }

    /// `openSession` as a new tab sends it, for `argv` or the login shell.
    func openSession(_ argv: [String]? = nil) -> Answer {
        let open = message(.openSession)
        xpc_dictionary_set_uint64(open, iGhostVTWireKey.columns, UInt64(iGhostVTProtocol.defaultColumns))
        xpc_dictionary_set_uint64(open, iGhostVTWireKey.rows, UInt64(iGhostVTProtocol.defaultRows))
        if let argv {
            let array = xpc_array_create(nil, 0)
            for argument in argv {
                xpc_array_append_value(array, xpc_string_create(argument))
            }
            xpc_dictionary_set_value(open, iGhostVTWireKey.command, array)
        }
        return ask(open)
    }

    func attach(_ sessionID: UInt64) -> Answer {
        let attach = message(.attachSession)
        xpc_dictionary_set_uint64(attach, iGhostVTWireKey.sessionID, sessionID)
        xpc_dictionary_set_bool(attach, iGhostVTWireKey.takeover, true)
        return ask(attach)
    }

    func write(_ text: String, to sessionID: UInt64) {
        let write = message(.write)
        xpc_dictionary_set_uint64(write, iGhostVTWireKey.sessionID, sessionID)
        setData(Data(text.utf8), iGhostVTWireKey.data, in: write)
        link.send(write)
    }

    func finish(_ operation: iGhostVTOperation, _ sessionID: UInt64) {
        let request = message(operation)
        xpc_dictionary_set_uint64(request, iGhostVTWireKey.sessionID, sessionID)
        _ = link.request(request, timeout: 10)
    }

    /// Closes a session opened at `openedAt`, once `adoptionGrace` is up.
    func closeSession(_ sessionID: UInt64, openedAt: DispatchTime) {
        let wait = milliseconds(.now(), openedAt + adoptionGrace)
        if wait > 0 {
            usleep(UInt32(wait * 1000))
        }
        finish(.closeSession, sessionID)
    }

    var isClosed: Bool {
        link.queue.sync { link.isClosed }
    }

    func close() {
        link.close()
    }
}

private let loadedDevice = loadDevice()

private func sessionID(of reply: xpc_object_t) -> UInt64 {
    xpc_dictionary_get_uint64(reply, iGhostVTWireKey.sessionID)
}

// MARK: - Measures

private func measureConnect(runs: Int) -> Bool {
    var ready: [Double] = []
    var hello: [Double] = []
    for run in 1 ... runs {
        guard let timed = TimedLink.connect(loadedDevice) else { return false }
        timed.close()
        ready.append(timed.ready)
        hello.append(timed.hello)
        say(String(format: "connect %2d  tls %6.1f  hello %6.1f ms", run, timed.ready, timed.hello))
        usleep(200_000)
    }
    print("SUMMARY connect  \(label) runs=\(runs)  tls \(spread(ready))  hello \(spread(hello)) ms")
    return true
}

private func measureTab(runs: Int) -> Bool {
    var hello: [Double] = []
    var opened: [Double] = []
    var shown: [Double] = []
    var shellStart: [Double] = []
    for run in 1 ... runs {
        guard let timed = TimedLink.connect(loadedDevice) else { return false }
        let asked = DispatchTime.now()
        let answer = timed.openSession()
        guard let reply = answer.success(within: 30) else {
            say("openSession: \(answer.failure)")
            timed.close()
            return false
        }
        let session = sessionID(of: reply)
        let first = timed.output.arrival(after: asked, within: 30)
        timed.closeSession(session, openedAt: answer.at)
        timed.close()
        guard let first else {
            say("session \(session) printed nothing in 30 s")
            return false
        }
        hello.append(timed.hello)
        opened.append(milliseconds(timed.start, answer.at))
        shown.append(milliseconds(timed.start, first))
        shellStart.append(milliseconds(asked, first))
        say(String(
            format: "tab %2d  hello %6.1f  open %6.1f  shell %6.1f ms  (open to shell %6.1f)",
            run, timed.hello, opened.last!, shown.last!, shellStart.last!,
        ))
        usleep(200_000)
    }
    print("SUMMARY tab      \(label) runs=\(runs)  hello \(spread(hello))  open \(spread(opened))  shell \(spread(shown))  open-to-shell \(spread(shellStart)) ms")
    return true
}

/// A login shell that printed 1000 lines, its link then dropped: what a
/// tab that lost its connection left behind.
private func filledShell() -> UInt64? {
    guard let timed = TimedLink.connect(loadedDevice) else { return nil }
    defer { timed.close() }
    let asked = DispatchTime.now()
    let answer = timed.openSession()
    guard let reply = answer.success(within: 30) else {
        say("openSession: \(answer.failure)")
        return nil
    }
    let session = sessionID(of: reply)
    _ = timed.output.arrival(after: asked, within: 30)
    timed.output.expect("\r\n999\r\n1000\r\n")
    timed.write("seq 1 1000\r", to: session)
    guard timed.output.found(within: 30) != nil else {
        say("session \(session) did not print its lines")
        timed.closeSession(session, openedAt: answer.at)
        return nil
    }
    usleep(500_000)
    return session
}

private func measureReattach(runs: Int) -> Bool {
    let given = options["session"].flatMap { UInt64($0) }
    guard let session = given ?? filledShell() else { return false }
    defer {
        if given == nil, let timed = TimedLink.connect(loadedDevice) {
            timed.finish(.closeSession, session)
            timed.close()
        }
    }
    var hello: [Double] = []
    var attached: [Double] = []
    var replay = 0
    var wire: UInt64 = 0
    for run in 1 ... runs {
        guard let timed = TimedLink.open(loadedDevice) else {
            say("TLS did not come up")
            return false
        }
        let helloAnswer = timed.sendHello()
        var attachAnswer = pipeline ? timed.attach(session) : nil
        guard timed.helloAnswered(helloAnswer) else {
            timed.close()
            return false
        }
        if attachAnswer == nil {
            attachAnswer = timed.attach(session)
        }
        guard let answer = attachAnswer, let reply = answer.success(within: 20) else {
            say("attach: \(attachAnswer?.failure ?? "")")
            timed.close()
            return false
        }
        replay = data(iGhostVTWireKey.data, in: reply)?.count ?? 0
        wire = timed.link.queue.sync { timed.link.frames.receivedWireByteCount }
        if given != nil, run == runs {
            timed.finish(.detachSession, session)
        }
        timed.close()
        hello.append(timed.hello)
        attached.append(milliseconds(timed.start, answer.at))
        say(String(
            format: "reattach %2d  tls %6.1f  hello %6.1f  attach %6.1f ms  replay %7d B  wire %7llu B",
            run, timed.ready, timed.hello, attached.last!, replay, wire,
        ))
        usleep(200_000)
    }
    print(
        "SUMMARY reattach \(label) runs=\(runs) pipeline=\(pipeline ? 1 : 0) compress=\(compress ? 1 : 0)"
            + "  hello \(spread(hello))  attach \(spread(attached)) ms  replay \(replay) B  wire \(wire) B",
    )
    return true
}

/// One of `measureTabs`'s tabs; written by its thread before the group is left.
private final class TabRun: @unchecked Sendable {
    var timed: TimedLink?
    var session: UInt64 = 0
    var openedAt = DispatchTime.now()
    var hello: Double?
    var shown: Double?
}

/// When `measureTabs` let its tabs go; set before any reads it.
private final class Moment: @unchecked Sendable {
    var at = DispatchTime.now()
}

private func measureTabs(runs: Int, count: Int) -> Bool {
    var firsts: [Double] = []
    var medians: [Double] = []
    var lasts: [Double] = []
    var lastHellos: [Double] = []
    var failed = 0
    for run in 1 ... runs {
        let tabs = (0 ..< count).map { _ in TabRun() }
        let go = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        let start = Moment()
        for tab in tabs {
            group.enter()
            Thread.detachNewThread {
                defer { group.leave() }
                go.wait()
                guard let timed = TimedLink.connect(loadedDevice, start: start.at) else { return }
                tab.timed = timed
                tab.hello = timed.hello
                let asked = DispatchTime.now()
                let answer = timed.openSession()
                guard let reply = answer.success(within: 30) else {
                    say("openSession: \(answer.failure)")
                    return
                }
                tab.session = sessionID(of: reply)
                tab.openedAt = answer.at
                if let first = timed.output.arrival(after: asked, within: 30) {
                    tab.shown = milliseconds(start.at, first)
                }
            }
        }
        start.at = .now()
        for _ in tabs {
            go.signal()
        }
        group.wait()
        for tab in tabs {
            guard let timed = tab.timed else { continue }
            if tab.session != 0 {
                timed.closeSession(tab.session, openedAt: tab.openedAt)
            }
            timed.close()
        }
        let shown = tabs.compactMap(\.shown).sorted()
        failed += count - shown.count
        guard let first = shown.first, let last = shown.last else {
            say("tabs \(run): none of \(count) showed a shell")
            return false
        }
        let lastHello = tabs.compactMap(\.hello).max() ?? 0
        firsts.append(first)
        medians.append(shown[shown.count / 2])
        lasts.append(last)
        lastHellos.append(lastHello)
        say(String(
            format: "tabs %2d  %d of %d  first %6.1f  median %6.1f  last %6.1f ms  (last hello %6.1f)  %@",
            run, shown.count, count, first, medians.last!, last, lastHello,
            shown.map { String(format: "%.0f", $0) }.joined(separator: " "),
        ))
        usleep(500_000)
    }
    print("SUMMARY tabs     \(label) runs=\(runs) tabs=\(count)  first \(spread(firsts))  median \(spread(medians))  last \(spread(lasts))  last-hello \(spread(lastHellos)) ms  failed \(failed)")
    return failed == 0
}

private func measureEcho(keys: Int) -> Bool {
    guard let timed = TimedLink.connect(loadedDevice) else { return false }
    defer { timed.close() }
    let answer = timed.openSession(["/bin/cat"])
    guard let reply = answer.success(within: 30) else {
        say("openSession: \(answer.failure)")
        return false
    }
    let session = sessionID(of: reply)
    defer { timed.closeSession(session, openedAt: answer.at) }
    var times: [Double] = []
    for index in 0 ..< keys {
        let token = "k\(index)z"
        timed.output.expect(token)
        let sent = DispatchTime.now()
        timed.write(token, to: session)
        guard let echoed = timed.output.found(within: 15) else {
            say("keystroke \(index) not echoed in 15 s")
            return false
        }
        times.append(milliseconds(sent, echoed))
        usleep(50000)
    }
    say("echo  " + times.map { String(format: "%.1f", $0) }.joined(separator: " "))
    print(String(format: "SUMMARY echo     %@ keys=%d  %@  max %.1f ms", label, keys, spread(times), times.max() ?? 0))
    return true
}

/// One cut: how long after the path came back a key echoed again.
private func measureRecover(cut: Double, run: Int) -> Bool {
    guard let shaper else { return false }
    guard var timed = TimedLink.connect(loadedDevice) else { return false }
    let opened = timed.openSession(["/bin/cat"])
    guard let reply = opened.success(within: 30) else {
        say("openSession: \(opened.failure)")
        timed.close()
        return false
    }
    let session = sessionID(of: reply)
    var probe = 0
    func type(on link: TimedLink) {
        probe += 1
        link.write("p\(probe)z", to: session)
    }
    // Keys flow before the cut.
    for _ in 0 ..< 5 {
        type(on: timed)
        usleep(200_000)
    }
    let cutAt = DispatchTime.now()
    let back = shaper.cut(for: cut)
    say(String(format: "recover %d: the path delivers nothing for %g s", run, cut))
    var lostAfter: Double?
    var attempts = 0
    var replaced: DispatchTime?
    let deadline = back + 90
    while DispatchTime.now() < deadline {
        if timed.isClosed {
            if lostAfter == nil {
                lostAfter = milliseconds(cutAt) / 1000
                say(String(format: "recover %d: the link was given up %.1f s into the cut", run, lostAfter!))
            }
            attempts += 1
            guard let next = TimedLink.open(loadedDevice) else {
                say("recover \(run): attempt \(attempts): TLS did not come up")
                usleep(500_000)
                continue
            }
            let hello = next.sendHello()
            let attach = next.attach(session)
            guard next.helloAnswered(hello), attach.success(within: 20) != nil else {
                say("recover \(run): attach: \(attach.failure)")
                next.close()
                usleep(500_000)
                continue
            }
            replaced = attach.at
            timed = next
            say(String(format: "recover %d: attempt %d took the session back, TLS in %.0f ms", run, attempts, next.ready))
        }
        type(on: timed)
        if let echoed = timed.output.arrival(after: max(back, replaced ?? back), within: 0.2) {
            let backIn = milliseconds(back, replaced ?? echoed) / 1000
            let echoIn = milliseconds(back, echoed) / 1000
            say(String(format: "recover %d: a key echoed %.2f s after the path came back", run, echoIn))
            print(String(
                format: "SUMMARY recover  %@ cut=%g run=%d  link %@  attempts %d  session back %+.2f s  key echoed %+.2f s",
                label, cut, run, lostAfter.map { String(format: "replaced (given up at %.1f s)", $0) } ?? "kept",
                attempts, backIn, echoIn,
            ))
            timed.finish(.closeSession, session)
            timed.close()
            return true
        }
    }
    say("recover \(run): no key echoed within 90 s of the path coming back")
    timed.close()
    if let cleanup = TimedLink.connect(loadedDevice) {
        cleanup.finish(.closeSession, session)
        cleanup.close()
    }
    return false
}

func runLatency() -> Int32 {
    let measures = (options["measure"] ?? (options["session"] != nil ? "reattach" : "connect,tab,reattach,tabs,echo"))
        .split(separator: ",").map(String.init)
    let isRecover = measures.contains("recover")
    let runs = max(1, Int(options["runs"] ?? "") ?? (isRecover ? 1 : 10))
    if roundTrip > 0 || isRecover {
        let added = Shaper(target: path.target, roundTripMilliseconds: roundTrip)
        guard added.start() else { fail("the shaper could not listen") }
        shaper = added
    }
    say("latency: \(label) version \(wireVersion) pipeline \(pipeline ? 1 : 0) compress \(compress ? 1 : 0)")
    for measure in measures {
        let ok: Bool
        switch measure {
        case "connect": ok = measureConnect(runs: runs)
        case "tab": ok = measureTab(runs: runs)
        case "reattach": ok = measureReattach(runs: runs)
        case "tabs": ok = measureTabs(runs: runs, count: max(1, Int(options["tabs"] ?? "") ?? 10))
        case "echo": ok = measureEcho(keys: max(1, Int(options["keys"] ?? "") ?? 40))
        case "recover":
            let cut = Double(options["cut"] ?? "") ?? 6
            ok = (1 ... runs).allSatisfy { measureRecover(cut: cut, run: $0) }
        default: fail("no measure \(measure)")
        }
        guard ok else {
            say("\(measure) failed")
            return 1
        }
    }
    return 0
}
