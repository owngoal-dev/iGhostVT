import Foundation
import Network
@preconcurrency import XPC

// remote-lab latency --state DIR --version X.Y.Z
//                    (--direct HOST:PORT | --service NAME | --relay FILE [--via HOST:PORT])
//                    [--measure LIST] [--rtt MS] [--runs N] [--tabs N] [--keys N]
//                    [--cut S] [--session SID] [--pipeline 0|1] [--compress 0|1]
//                    [--false-start 0|1] [--spare 0|1]
//                    [--flood S] [--bulk MIB]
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
//             each until the terminal echoes it; a return every 64 keeps
//             the line short of the terminal's 1024-byte limit
//   recover   alone, `--runs` default 1: keys every 0.2 s while the path
//             delivers nothing for `--cut` seconds (default 6; 6 and 60 are
//             `netem-proxy.py`'s `flapping` and `deadzone` blackouts): from
//             the path's return until a key echoes — on the same link, or
//             on a new one that takes the session back once the heartbeat
//             gave the old one up (as the app's does, after
//             `RemoteAccess.linkReplyLimit`), dialled again 0.5 s after
//             each attempt that fails
//   interrupt Ctrl-C into a shell's `base64 -i /dev/urandom` once it has
//             flooded for `--flood` seconds (default 4): from the key until
//             the shell's trap prints, behind everything queued before it
//             (the backlog), with the flood's rate over its last second
//   bulk      `--bulk` MiB of random bytes (default 32) printed as base64:
//             from the open's answer until the last line, and the rate
//
// `--measure` takes a comma list (default `connect,tab,reattach,tabs,echo`).
// `--rtt MS` puts `Shaper` in front of the path to add that round trip;
// `recover` always goes through it. `--session SID` times reattach on that
// session, detached after the last run, instead of a shell of its own.
// `--pipeline 0` attaches only after the hello's answer; `--compress 0`
// does not offer compression; `--false-start 0` offers no ALPN, so TLS
// never False Starts, as with a host on 1.7.0 (462). `--spare 1` times
// `tab`, `reattach` and `tabs` as the app does with a spare connection
// (`RemoteSpareLinks`): the link a run needs was dialled ahead, through
// TLS and a hello marked `spare`, and is taken when the clock starts, with
// a ping whose answer counts as the hello's — one per host, so of `tabs`
// only the first has it — and the next is dialled behind it. Every measure
// ends with a `SUMMARY` line.
// Sessions it opens it closes, none sooner than `adoptionGrace`: as it
// goes, and through `Ledger` whatever is left at the end, after a failure,
// or on Ctrl-C; a session it could not close fails the run.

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
        return (
            "service",
            .service(name: service, type: RemoteAccess.serviceType, domain: "local.", interface: nil),
            false
        )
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
private let usesSpare = options["spare"] == "1"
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
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    /// Runs as the answer lands, whether or not anyone still waits for it.
    private let onAnswer: ((xpc_object_t, DispatchTime) -> Void)?
    private var answered: (reply: xpc_object_t, at: DispatchTime)?

    init(onAnswer: ((xpc_object_t, DispatchTime) -> Void)? = nil) {
        self.onAnswer = onAnswer
    }

    func set(_ reply: xpc_object_t) {
        let now = DispatchTime.now()
        lock.withLock { answered = (reply, now) }
        onAnswer?(reply, now)
        done.signal()
    }

    var reply: xpc_object_t? {
        lock.withLock { answered?.reply }
    }

    var at: DispatchTime {
        lock.withLock { answered?.at } ?? .now()
    }

    /// The answer, whatever it says, or nil if none came within `timeout`.
    func wait(within timeout: TimeInterval) -> xpc_object_t? {
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        return reply
    }

    /// The answer when it is a success, or nil.
    func success(within timeout: TimeInterval) -> xpc_object_t? {
        guard let reply = wait(within: timeout), code(of: reply) == .success else { return nil }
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
    private(set) var start: DispatchTime
    let output = OutputWatch()
    private(set) var ready = 0.0
    private(set) var hello = 0.0

    private init(device: LabDevice, link: LabLink, start: DispatchTime) {
        self.device = device
        self.link = link
        self.start = start
    }

    /// TLS up, or nil — the attempt closed — after `timeout`.
    static func open(
        _ device: LabDevice,
        to endpoint: NWEndpoint = dialled,
        start: DispatchTime = .now(),
        timeout: TimeInterval = 20,
    ) -> TimedLink? {
        let key = RemoteTLS.Key(identity: Data(device.deviceID.utf8), secret: device.deviceKey)
        let link = LabLink(to: endpoint, hostID: device.hostID, key: key, isRelayed: path.isRelayed)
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
    static func connect(
        _ device: LabDevice,
        to endpoint: NWEndpoint = dialled,
        start: DispatchTime = .now(),
        asSpare: Bool = false,
    ) -> TimedLink? {
        guard let timed = open(device, to: endpoint, start: start) else {
            say("TLS did not come up")
            return nil
        }
        let answer = timed.sendHello(asSpare: asSpare)
        guard timed.helloAnswered(answer) else {
            timed.close()
            return nil
        }
        return timed
    }

    /// Taken as a spare: what a run times starts now, TLS and the hello
    /// long since done. The app asks for a sign of life, which stands for
    /// the hello's answer.
    func taken(at moment: DispatchTime) -> Answer {
        start = moment
        ready = 0
        return ask(message(.ping))
    }

    /// The hello as `RemoteDaemonLink` sends it.
    func sendHello(asSpare: Bool = false) -> Answer {
        let hello = message(.hello)
        if asSpare {
            xpc_dictionary_set_bool(hello, iGhostVTWireKey.spare, true)
        }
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

    func ask(_ request: xpc_object_t, onAnswer: ((xpc_object_t, DispatchTime) -> Void)? = nil) -> Answer {
        let answer = Answer(onAnswer: onAnswer)
        link.send(request) { answer.set($0) }
        return answer
    }

    /// `openSession` as a new tab sends it, for `argv` or the login shell;
    /// the ledger knows of it before it leaves, and of the session it opens
    /// however late the answer.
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
        let request = Ledger.sending()
        return ask(open) { reply, at in
            Ledger.answered(request, reply, at: at)
        }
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

    /// Closes a session this run opened, once `adoptionGrace` from its
    /// opening is up; false, having said why, if the host did not.
    func closeSession(_ sessionID: UInt64) -> Bool {
        if let openedAt = Ledger.openedAt(sessionID) {
            let wait = milliseconds(.now(), openedAt + adoptionGrace)
            if wait > 0 {
                usleep(UInt32(wait * 1000))
            }
        }
        let close = message(.closeSession)
        xpc_dictionary_set_uint64(close, iGhostVTWireKey.sessionID, sessionID)
        let answer = ask(close)
        let answerCode = answer.wait(within: 10).flatMap { code(of: $0) }
        guard answerCode == .success || answerCode == .unknownSession else {
            say("closeSession \(sessionID): \(answer.failure)")
            return false
        }
        Ledger.closed(sessionID)
        return true
    }

    /// Done with this link after `answer` failed: closed, or kept up while
    /// an unanswered `openSession` may still open a session.
    func giveUp(after answer: Answer) {
        if answer.reply == nil {
            Ledger.park(self)
        } else {
            close()
        }
    }

    var isClosed: Bool {
        link.queue.sync { link.isClosed }
    }

    func close() {
        link.close()
    }
}

// MARK: - Sessions left open

/// The sessions this run opened and has not closed, the `openSession`s
/// still unanswered, and the links kept up for them.
private enum Ledger {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var sessions: [UInt64: DispatchTime] = [:]
    private nonisolated(unsafe) static var awaited: Set<Int> = []
    private nonisolated(unsafe) static var lastRequest = 0
    /// `openSession`s whose link went away before they were answered: the
    /// host may have opened a session nobody here knows the id of.
    private nonisolated(unsafe) static var lost = 0
    private nonisolated(unsafe) static var parked: [TimedLink] = []
    private nonisolated(unsafe) static var isSettling = false

    /// An `openSession` about to be sent. Once the run is settling (Ctrl-C),
    /// nothing more is opened: the caller waits here for the exit.
    static func sending() -> Int {
        let request: Int? = lock.withLock {
            guard !isSettling else { return nil }
            lastRequest += 1
            awaited.insert(lastRequest)
            return lastRequest
        }
        guard let request else {
            while true {
                sleep(60)
            }
        }
        return request
    }

    static func answered(_ request: Int, _ reply: xpc_object_t, at moment: DispatchTime) {
        lock.withLock {
            awaited.remove(request)
            switch code(of: reply) {
            case .success?: sessions[sessionID(of: reply)] = moment
            case nil: lost += 1
            default: break
            }
        }
    }

    static func closed(_ sessionID: UInt64) {
        lock.withLock { sessions[sessionID] = nil }
    }

    static func openedAt(_ sessionID: UInt64) -> DispatchTime? {
        lock.withLock { sessions[sessionID] }
    }

    static func park(_ link: TimedLink) {
        lock.withLock { parked.append(link) }
    }

    /// Closes `only`, or every session open once the `openSession`s in
    /// flight had 10 s to answer, over a link of its own straight to the
    /// path, past the shaper. False, having said why, if one may stay open:
    /// a close that failed, or an `openSession` never answered.
    static func settle(_ only: [UInt64]? = nil) -> Bool {
        if only == nil {
            lock.withLock { isSettling = true }
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline, lock.withLock({ !awaited.isEmpty }) {
                usleep(100_000)
            }
        }
        let left = only ?? lock.withLock { sessions.keys.sorted() }
        var settled = true
        if !left.isEmpty {
            if let cleanup = TimedLink.connect(loadedDevice, to: path.target) {
                for sessionID in left {
                    settled = cleanup.closeSession(sessionID) && settled
                }
                cleanup.close()
            } else {
                settled = false
            }
        }
        let (stillOpen, unanswered, links) = lock.withLock {
            defer {
                if only == nil {
                    parked.removeAll()
                }
            }
            let open = sessions.keys.filter { only?.contains($0) ?? true }.sorted()
            return (open, only == nil ? awaited.count + lost : 0, only == nil ? parked : [])
        }
        if !stillOpen.isEmpty {
            say("error: could not close session(s) \(stillOpen) on the host")
            settled = false
        }
        if unanswered > 0 {
            say("error: \(unanswered) openSession(s) went unanswered; the host may hold a session this run could not close")
            settled = false
        }
        for link in links {
            link.close()
        }
        return settled
    }
}

/// Ctrl-C closes what this run opened before it exits; a second one
/// leaves at once.
private nonisolated(unsafe) var interruption: DispatchSourceSignal?

private func settleOnInterrupt() {
    signal(SIGINT, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: DispatchQueue(label: "remote-lab.interrupt"))
    source.setEventHandler {
        signal(SIGINT, SIG_DFL)
        say("interrupted: closing the sessions this run opened (Ctrl-C again leaves them)")
        exit(Ledger.settle() ? 130 : 1)
    }
    source.resume()
    interruption = source
}

private let loadedDevice = loadDevice()

private func sessionID(of reply: xpc_object_t) -> UInt64 {
    xpc_dictionary_get_uint64(reply, iGhostVTWireKey.sessionID)
}

// MARK: - Measures

/// `--spare 1`: the one spare, dialled ahead as the app's
/// `RemoteSpareLinks` dials one.
private enum Spare {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var next: TimedLink?
    private nonisolated(unsafe) static var dialling: Thread?
    private static let dialled = DispatchSemaphore(value: 0)

    /// The spare, once it is through (outside any clock), and the next
    /// dialled behind it.
    static func take() -> TimedLink? {
        let isDialling = lock.withLock { dialling != nil }
        if isDialling {
            dialled.wait()
        }
        let spare = lock.withLock { () -> TimedLink? in
            defer { next = nil }
            return next
        } ?? TimedLink.connect(loadedDevice, asSpare: true)
        guard let spare else { return nil }
        dialNext()
        return spare
    }

    private static func dialNext() {
        let thread = Thread {
            let spare = TimedLink.connect(loadedDevice, asSpare: true)
            lock.withLock {
                next = spare
                dialling = nil
            }
            dialled.signal()
        }
        lock.withLock { dialling = thread }
        thread.start()
    }

    static func close() {
        let isDialling = lock.withLock { dialling != nil }
        if isDialling {
            dialled.wait()
        }
        lock.withLock { () -> TimedLink? in
            defer { next = nil }
            return next
        }?.close()
    }
}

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
        guard let timed = usesSpare ? Spare.take() : TimedLink.connect(loadedDevice) else { return false }
        if usesSpare, !timed.helloAnswered(timed.taken(at: .now())) {
            timed.close()
            return false
        }
        let asked = DispatchTime.now()
        let answer = timed.openSession()
        guard let reply = answer.success(within: 30) else {
            say("openSession: \(answer.failure)")
            timed.giveUp(after: answer)
            return false
        }
        let session = sessionID(of: reply)
        let first = timed.output.arrival(after: asked, within: 30)
        let closed = timed.closeSession(session)
        timed.close()
        guard let first else {
            say("session \(session) printed nothing in 30 s")
            return false
        }
        guard closed else { return false }
        hello.append(timed.hello)
        opened.append(milliseconds(timed.start, answer.at))
        shown.append(milliseconds(timed.start, first))
        shellStart.append(milliseconds(asked, first))
        say(String(
            format: "tab %2d  hello %6.1f  open %6.1f  shell %6.1f ms  (open to shell %6.1f)",
            run,
            timed.hello,
            opened.last!,
            shown.last!,
            shellStart.last!,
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
    let asked = DispatchTime.now()
    let answer = timed.openSession()
    guard let reply = answer.success(within: 30) else {
        say("openSession: \(answer.failure)")
        timed.giveUp(after: answer)
        return nil
    }
    let session = sessionID(of: reply)
    _ = timed.output.arrival(after: asked, within: 30)
    timed.output.expect("\r\n999\r\n1000\r\n")
    timed.write("seq 1 1000\r", to: session)
    let filled = timed.output.found(within: 30) != nil
    if filled {
        usleep(500_000)
    } else {
        say("session \(session) did not print its lines")
    }
    timed.close()
    return filled ? session : nil
}

private func measureReattach(runs: Int) -> Bool {
    let given = options["session"].flatMap { UInt64($0) }
    guard let session = given ?? filledShell() else { return false }
    var hello: [Double] = []
    var attached: [Double] = []
    var replay = 0
    var wire: UInt64 = 0
    for run in 1 ... runs {
        let spare = usesSpare ? Spare.take() : nil
        guard let timed = spare ?? TimedLink.open(loadedDevice) else {
            say("TLS did not come up")
            return false
        }
        let helloAnswer = spare?.taken(at: .now()) ?? timed.sendHello()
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
            run,
            timed.ready,
            timed.hello,
            attached.last!,
            replay,
            wire,
        ))
        usleep(200_000)
    }
    print(
        "SUMMARY reattach \(label) runs=\(runs) pipeline=\(pipeline ? 1 : 0) compress=\(compress ? 1 : 0)"
            + "  hello \(spread(hello))  attach \(spread(attached)) ms  replay \(replay) B  wire \(wire) B",
    )
    return given != nil || Ledger.settle([session])
}

/// One of `measureTabs`'s tabs; written by its thread before the group is left.
private final class TabRun: @unchecked Sendable {
    var timed: TimedLink?
    var session: UInt64 = 0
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
        let spare = usesSpare ? Spare.take() : nil
        for (index, tab) in tabs.enumerated() {
            group.enter()
            Thread.detachNewThread {
                defer { group.leave() }
                go.wait()
                guard let timed = index == 0 && spare != nil ? spare : TimedLink.connect(loadedDevice, start: start.at) else { return }
                if timed === spare {
                    guard timed.helloAnswered(timed.taken(at: start.at)) else { return }
                }
                tab.timed = timed
                tab.hello = timed.hello
                let asked = DispatchTime.now()
                let answer = timed.openSession()
                guard let reply = answer.success(within: 30) else {
                    say("openSession: \(answer.failure)")
                    tab.timed = nil
                    timed.giveUp(after: answer)
                    return
                }
                tab.session = sessionID(of: reply)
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
        var closed = true
        for tab in tabs {
            guard let timed = tab.timed else { continue }
            if tab.session != 0 {
                closed = timed.closeSession(tab.session) && closed
            }
            timed.close()
        }
        guard closed else { return false }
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
            run,
            shown.count,
            count,
            first,
            medians.last!,
            last,
            lastHello,
            shown.map { String(format: "%.0f", $0) }.joined(separator: " "),
        ))
        usleep(500_000)
    }
    print("SUMMARY tabs     \(label) runs=\(runs) tabs=\(count)  first \(spread(firsts))  median \(spread(medians))  last \(spread(lasts))  last-hello \(spread(lastHellos)) ms  failed \(failed)")
    return failed == 0
}

private func measureEcho(keys: Int) -> Bool {
    guard let timed = TimedLink.connect(loadedDevice) else { return false }
    let answer = timed.openSession(["/bin/cat"])
    guard let reply = answer.success(within: 30) else {
        say("openSession: \(answer.failure)")
        timed.giveUp(after: answer)
        return false
    }
    let session = sessionID(of: reply)
    defer { timed.close() }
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
        // A line holds at most 1024 bytes (MAX_CANON); past it the
        // terminal stops echoing.
        if (index + 1) % 64 == 0 {
            timed.write("\r", to: session)
        }
        usleep(50000)
    }
    say("echo  " + times.map { String(format: "%.1f", $0) }.joined(separator: " "))
    print(String(format: "SUMMARY echo     %@ keys=%d  %@  max %.1f ms", label, keys, spread(times), times.max() ?? 0))
    return timed.closeSession(session)
}

/// One cut: how long after the path came back a key echoed again.
private func measureRecover(cut: Double, run: Int) -> Bool {
    guard let shaper else { return false }
    guard var timed = TimedLink.connect(loadedDevice) else { return false }
    let opened = timed.openSession(["/bin/cat"])
    guard let reply = opened.success(within: 30) else {
        say("openSession: \(opened.failure)")
        timed.giveUp(after: opened)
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
            say(String(
                format: "recover %d: attempt %d took the session back, TLS in %.0f ms",
                run,
                attempts,
                next.ready
            ))
        }
        type(on: timed)
        if let echoed = timed.output.arrival(after: max(back, replaced ?? back), within: 0.2) {
            let backIn = milliseconds(back, replaced ?? echoed) / 1000
            let echoIn = milliseconds(back, echoed) / 1000
            say(String(format: "recover %d: a key echoed %.2f s after the path came back", run, echoIn))
            print(String(
                format: "SUMMARY recover  %@ cut=%g run=%d  link %@  attempts %d  session back %+.2f s  key echoed %+.2f s",
                label,
                cut,
                run,
                lostAfter.map { String(format: "replaced (given up at %.1f s)", $0) } ?? "kept",
                attempts,
                backIn,
                echoIn,
            ))
            let closed = timed.closeSession(session)
            timed.close()
            return closed
        }
    }
    say("recover \(run): no key echoed within 90 s of the path coming back")
    timed.close()
    return false
}

// MARK: - Floods

/// A flooding session's output: counted, its marker looked for in what
/// arrives, and only a tail kept — never the stream, which runs to tens of
/// megabytes.
private final class FloodWatch: @unchecked Sendable {
    private let lock = NSLock()
    private let changed = DispatchSemaphore(value: 0)
    private var tail = Data()
    private var total = 0
    private var marker: Data?
    private var found: (at: DispatchTime, total: Int)?
    /// (when, total) every 10 ms or so, for the last two seconds: a flood
    /// brings tens of thousands of events a second.
    private var recent: [(at: DispatchTime, total: Int)] = []

    func received(_ bytes: Data) {
        let now = DispatchTime.now()
        lock.withLock {
            total += bytes.count
            if let last = recent.last, milliseconds(last.at, now) < 10 {
                recent[recent.count - 1].total = total
            } else {
                recent.append((now, total))
            }
            while let first = recent.first, milliseconds(first.at, now) > 2000 {
                recent.removeFirst()
            }
            guard let marker, found == nil else { return }
            tail.append(bytes)
            if tail.range(of: marker) != nil {
                found = (now, total)
            }
            if tail.count >= marker.count {
                tail.removeFirst(tail.count - (marker.count - 1))
            }
        }
        changed.signal()
    }

    /// Looks for `text` in what arrives from now on; how much came before.
    func expect(_ text: String) -> Int {
        lock.withLock {
            marker = Data(text.utf8)
            tail.removeAll()
            found = nil
            return total
        }
    }

    func found(within timeout: TimeInterval) -> (at: DispatchTime, total: Int)? {
        let deadline = DispatchTime.now() + timeout
        while true {
            if let found = lock.withLock({ found }) {
                return found
            }
            if changed.wait(timeout: deadline) == .timedOut {
                return lock.withLock { found }
            }
        }
    }

    /// Bytes a second over the last `seconds`.
    func rate(over seconds: Double) -> Double {
        lock.withLock {
            let now = DispatchTime.now()
            guard let from = recent.first(where: { milliseconds($0.at, now) <= seconds * 1000 }),
                  let last = recent.last, last.total > from.total
            else { return 0 }
            return Double(last.total - from.total) / max(milliseconds(from.at, last.at) / 1000, 0.001)
        }
    }
}

extension TimedLink {
    /// Sends this link's output to `watch` rather than `output`.
    fileprivate func watchFlood(_ watch: FloodWatch) {
        link.queue.sync {
            link.onEvent = { event in
                if xpc_dictionary_get_uint64(event, iGhostVTWireKey.event) == iGhostVTEvent.output.rawValue,
                   let bytes = data(iGhostVTWireKey.data, in: event)
                {
                    watch.received(bytes)
                }
            }
        }
    }
}

private func mebibytes(_ bytes: Double) -> Double {
    bytes / 1_048_576
}

private func measureInterrupt(runs: Int) -> Bool {
    let flood = Double(options["flood"] ?? "") ?? 4
    var answered: [Double] = []
    var backlogs: [Double] = []
    var rates: [Double] = []
    for run in 1 ... runs {
        guard let timed = TimedLink.connect(loadedDevice) else { return false }
        let watch = FloodWatch()
        timed.watchFlood(watch)
        let answer = timed.openSession([
            "/bin/sh", "-c", "trap 'printf \"\\nINTR-%s\\n\" DONE; exit 0' INT; base64 -b 76 -i /dev/urandom",
        ])
        guard let reply = answer.success(within: 30) else {
            say("openSession: \(answer.failure)")
            timed.giveUp(after: answer)
            return false
        }
        let session = sessionID(of: reply)
        usleep(UInt32(flood * 1_000_000))
        let rate = watch.rate(over: 1)
        let before = watch.expect("INTR-DONE")
        let sent = DispatchTime.now()
        timed.write("\u{03}", to: session)
        guard let found = watch.found(within: 180) else {
            say("interrupt \(run): the shell did not answer Ctrl-C within 180 s")
            _ = timed.closeSession(session)
            timed.close()
            return false
        }
        answered.append(milliseconds(sent, found.at))
        backlogs.append(Double(found.total - before) / 1024)
        rates.append(mebibytes(rate))
        say(String(
            format: "interrupt %2d  flood %6.2f MiB/s  backlog %8.1f KiB  answered %8.1f ms",
            run,
            rates.last!,
            backlogs.last!,
            answered.last!,
        ))
        let closed = timed.closeSession(session)
        timed.close()
        guard closed else { return false }
        usleep(500_000)
    }
    print(
        "SUMMARY interrupt \(label) runs=\(runs) flood=\(flood)s  answered \(spread(answered)) ms"
            + "  backlog \(spread(backlogs)) KiB  flood \(spread(rates)) MiB/s",
    )
    return true
}

private func measureBulk(runs: Int) -> Bool {
    let size = max(1, Int(options["bulk"] ?? "") ?? 32)
    var seconds: [Double] = []
    var rates: [Double] = []
    var received = 0
    for run in 1 ... runs {
        guard let timed = TimedLink.connect(loadedDevice) else { return false }
        let watch = FloodWatch()
        timed.watchFlood(watch)
        _ = watch.expect("BULK-DONE")
        let answer = timed.openSession([
            "/bin/sh", "-c", "head -c \(size << 20) /dev/urandom | base64 -b 76; printf '\\nBULK-%s\\n' DONE",
        ])
        guard let reply = answer.success(within: 30) else {
            say("openSession: \(answer.failure)")
            timed.giveUp(after: answer)
            return false
        }
        let session = sessionID(of: reply)
        guard let found = watch.found(within: 600) else {
            say("bulk \(run): the output did not end within 600 s")
            _ = timed.closeSession(session)
            timed.close()
            return false
        }
        received = found.total
        let elapsed = milliseconds(answer.at, found.at) / 1000
        seconds.append(elapsed)
        rates.append(mebibytes(Double(found.total)) / elapsed)
        say(String(
            format: "bulk %2d  %.1f MiB in %6.2f s  %6.2f MiB/s",
            run,
            mebibytes(Double(found.total)),
            elapsed,
            rates.last!
        ))
        let closed = timed.closeSession(session)
        timed.close()
        guard closed else { return false }
        usleep(500_000)
    }
    print(String(
        format: "SUMMARY bulk     %@ runs=%d  %.1f MiB  seconds %@  rate %@ MiB/s",
        label,
        runs,
        mebibytes(Double(received)),
        spread(seconds),
        spread(rates),
    ))
    return true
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
    settleOnInterrupt()
    say("latency: \(label) version \(wireVersion) pipeline \(pipeline ? 1 : 0) compress \(compress ? 1 : 0) spare \(usesSpare ? 1 : 0)")
    var status: Int32 = 0
    for measure in measures {
        let ok: Bool
        switch measure {
        case "connect": ok = measureConnect(runs: runs)
        case "tab": ok = measureTab(runs: runs)
        case "reattach": ok = measureReattach(runs: runs)
        case "tabs": ok = measureTabs(runs: runs, count: max(1, Int(options["tabs"] ?? "") ?? 10))
        case "echo": ok = measureEcho(keys: max(1, Int(options["keys"] ?? "") ?? 40))
        case "interrupt": ok = measureInterrupt(runs: runs)
        case "bulk": ok = measureBulk(runs: runs)
        case "recover":
            let cut = Double(options["cut"] ?? "") ?? 6
            ok = (1 ... runs).allSatisfy { measureRecover(cut: cut, run: $0) }
        default: fail("no measure \(measure)")
        }
        guard ok else {
            say("\(measure) failed")
            status = 1
            break
        }
    }
    if usesSpare {
        Spare.close()
    }
    if !Ledger.settle() {
        status = 1
    }
    return status
}
