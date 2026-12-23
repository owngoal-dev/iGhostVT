import Darwin
import Dispatch
import Foundation
import XPC

// What a reload does when its other side is late, gone, or not listening. The
// supervisor's checks run against this harness started again as io's stand-in,
// which answers the way its name says.

private let standInDirectoryPrefix = "ighostvt-harness-stand-in-"
private let lateAnswer: DispatchTimeInterval = .milliseconds(1500)

/// Never returns in a process started as io's stand-in.
func standInForIOIfAsked() {
    let own = URL(fileURLWithPath: CommandLine.arguments[0])
    guard own.deletingLastPathComponent().lastPathComponent.hasPrefix(standInDirectoryPrefix),
          CommandLine.arguments.contains(IOWire.socketArgument)
    else { return }
    let answersLate = own.lastPathComponent == "late"
    signal(SIGPIPE, SIG_IGN)
    let queue = DispatchQueue(label: "wiki.qaq.ighostvt.harness.stand-in")
    let channel = IOChannel(descriptor: IOWire.socketDescriptor, queue: queue)
    var reloadsAsked = 0
    channel.onClosed = { exit(EXIT_SUCCESS) }
    channel.onFrame = { [unowned channel] header, payload in
        guard header.kind == .request, header.tag != 0, let message = IOCodec.decode(payload) else { return }
        let peer = header.peer
        let tag = header.tag
        let answer = { _ = channel.send(.reply, peer: peer, tag: tag, object: XPCMessage.reply(.success)) }
        switch iGhostVTOperation(rawValue: xpc_dictionary_get_uint64(message, iGhostVTWireKey.operation)) {
        case .reloadHelpers where answersLate:
            reloadsAsked += 1
            if reloadsAsked == 1 {
                queue.asyncAfter(deadline: .now() + lateAnswer, execute: answer)
            }
        case .shutdown:
            answer()
            channel.flushBlocking()
            exit(EXIT_SUCCESS)
        default:
            answer()
        }
    }
    queue.sync { channel.activate() }
    dispatchMain()
}

private func startSupervisor(_ executablePath: String) -> IOSupervisor? {
    let supervisor = IOSupervisor(queue: harnessQueue, executablePath: executablePath)
    supervisor.onShutdownExit = {}
    var started = false
    harnessQueue.sync { started = (try? supervisor.start()) != nil }
    check(started, "an io for the check spawns")
    return started ? supervisor : nil
}

private func attach(_ peerID: UInt64, to supervisor: IOSupervisor) -> HarnessPeer {
    let peer = HarnessPeer(peerID: peerID)
    peer.supervisor = supervisor
    harnessQueue.sync { supervisor.register(peer) }
    return peer
}

private func reload(
    _ supervisor: IOSupervisor,
    keeping peerID: UInt64
) -> (outcome: IOSupervisor.Reload?, seconds: Double) {
    let done = DispatchSemaphore(value: 0)
    var outcome: IOSupervisor.Reload?
    let began = Date()
    harnessQueue.async {
        supervisor.reload(keeping: peerID) { result in
            outcome = result
            done.signal()
        }
    }
    _ = done.wait(timeout: .now() + 8)
    return (outcome, Date().timeIntervalSince(began))
}

private func end(_ supervisor: IOSupervisor) {
    _ = request(supervisor, from: attach(99, to: supervisor), .shutdown, timeout: 3)
    _ = waitUntil(3) { harnessQueue.sync { !supervisor.isRunning } }
}

private func isUnanswered(_ outcome: IOSupervisor.Reload?) -> Bool {
    if case .unanswered? = outcome {
        return true
    }
    return false
}

private func seconds(_ value: Double) -> String {
    String(format: "%.2f s", value)
}

private func frame(_ kind: IOWire.Kind, peer: UInt64, tag: UInt64, _ object: xpc_object_t?) -> [UInt8] {
    var payload: [UInt8] = []
    if let object {
        _ = IOCodec.encode(object, into: &payload)
    }
    var bytes: [UInt8] = []
    IOWire.appendHeader(IOWire.Header(kind: kind, peer: peer, tag: tag, payloadByteCount: payload.count), to: &bytes)
    return bytes + payload
}

/// Reads whole frames off `descriptor` until `stop` says so or `timeout` passes.
private func readFrames(
    from descriptor: Int32,
    timeout: TimeInterval,
    until stop: (IOWire.Header, UnsafeRawBufferPointer) -> Bool,
) {
    var collected: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        var readable = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&readable, 1, 100) > 0 else { continue }
        let count = read(descriptor, &chunk, chunk.count)
        guard count > 0 else { return }
        collected.append(contentsOf: chunk[0 ..< count])
        var consumed = 0
        var stopped = false
        collected.withUnsafeBytes { bytes in
            while !stopped, bytes.count - consumed >= IOWire.headerByteCount {
                let rest = UnsafeRawBufferPointer(rebasing: bytes[consumed...])
                guard let header = IOWire.decodeHeader(rest) else {
                    stopped = true
                    return
                }
                let frameCount = IOWire.headerByteCount + header.payloadByteCount
                guard rest.count >= frameCount else { return }
                stopped = stop(header, UnsafeRawBufferPointer(rebasing: rest[IOWire.headerByteCount ..< frameCount]))
                consumed += frameCount
            }
        }
        collected.removeFirst(consumed)
        if stopped {
            return
        }
    }
}

private func runChannelFlushTest() {
    print("a blocking flush toward a reader that stopped taking")
    var pair: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return check(false, "a socket pair for the channel") }
    let channel = IOChannel(descriptor: pair[0], queue: harnessQueue)
    let payload = [UInt8](repeating: 0x78, count: 60 * 1024)
    let event = xpc_dictionary_create(nil, nil, 0)
    payload.withUnsafeBytes { xpc_dictionary_set_data(event, "d", $0.baseAddress!, $0.count) }
    var queued = 0
    channel.onPendingChange = { queued = $0 }
    var sent = 0
    harnessQueue.sync {
        channel.activate()
        while queued < 1 << 20 {
            channel.send(.event, peer: 1, tag: 0, object: event)
            sent += 1
        }
    }
    let queuedBefore = queued
    let began = Date()
    let gaveUp = harnessQueue.sync { !channel.flushBlocking(withinSeconds: 1) }
    let took = Date().timeIntervalSince(began)
    check(gaveUp && took > 0.9 && took < 4, "it gives up at its deadline (\(seconds(took)))")
    check(
        harnessQueue.sync { queued } == queuedBefore && queuedBefore > 0,
        "with what was not written still queued (\(queuedBefore >> 10) KiB)",
    )

    var whole = 0
    let finished = DispatchSemaphore(value: 0)
    let reader = pair[1]
    Thread.detachNewThread {
        readFrames(from: reader, timeout: 10) { header, body in
            if header.kind == .event, header.peer == 1, body.count > payload.count {
                whole += 1
            }
            return whole == sent
        }
        finished.signal()
    }
    check(harnessQueue.sync { channel.flushBlocking(withinSeconds: 10) }, "it goes through once the reader takes again")
    _ = finished.wait(timeout: .now() + 10)
    check(whole == sent, "and every frame arrives whole, the half-written one included (\(whole) of \(sent))")
    harnessQueue.sync { channel.close() }
    close(reader)
}

private func runChannelCloseInHandlerTest() {
    print("a channel closed from inside a frame's handler")
    var pair: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return check(false, "a socket pair for the channel") }
    let receiver = IOChannel(descriptor: pair[0], queue: harnessQueue)
    let sender = IOChannel(descriptor: pair[1], queue: harnessQueue)
    var handled = 0
    var closed = 0
    var readBehind = 0
    receiver.onFrame = { [unowned receiver] _, _ in
        handled += 1
        readBehind = max(readBehind, receiver.byteCountReadPastFrame)
        receiver.close()
    }
    receiver.onClosed = { closed += 1 }
    let event = xpc_dictionary_create(nil, nil, 0)
    xpc_dictionary_set_string(event, "d", "one of three")
    harnessQueue.sync {
        receiver.activate()
        sender.activate()
        for _ in 0 ..< 3 {
            sender.send(.event, peer: 1, tag: 0, object: event)
        }
    }
    check(waitUntil(3) { harnessQueue.sync { closed == 1 } }, "it closes once the handler has returned")
    check(harnessQueue.sync { handled } == 1, "no later frame of the same read is handled")
    check(readBehind > 0, "and the handler could tell more had been read behind its frame (\(readBehind) bytes)")
    harnessQueue.sync { sender.close() }
}

private func runServiceListenerTest() {
    print("a Mach service launchd does not hand over")
    let delays = ServiceListener.retryDelays
    ServiceListener.retryDelays = [.milliseconds(50), .milliseconds(100)]
    defer { ServiceListener.retryDelays = delays }
    var lost = false
    var connections = 0
    let listener = ServiceListener(
        name: "wiki.qaq.ighostvt.harness.nobody-\(getpid())",
        queue: harnessQueue,
        onConnection: { _ in connections += 1 },
        onLost: { lost = true },
    )
    let began = Date()
    check(harnessQueue.sync { listener.start() }, "a listener is made all the same; the refusal comes later")
    check(waitUntil(10) { harnessQueue.sync { lost } }, "it is given up after being asked for again")
    let took = Date().timeIntervalSince(began)
    check(
        harnessQueue.sync { listener.refusals } == 3 && took > 0.14 && connections == 0,
        "once for each wait it was given, and once more (\(harnessQueue.sync { listener.refusals }) refusals in \(seconds(took)))",
    )
}

private func runTrailingInputTest(ioBinary: String) {
    print("a reload io finds more input behind")
    guard let (pid, link) = try? ChildLauncher.spawnWithSocket(executablePath: ioBinary, logPrefix: "io") else {
        return check(false, "an io for the check spawns")
    }
    defer {
        close(link)
        var status: Int32 = 0
        waitpid(pid, &status, 0)
    }
    func code(ofReply tag: UInt64) -> iGhostVTReplyCode? {
        var found: iGhostVTReplyCode?
        readFrames(from: link, timeout: 10) { header, body in
            guard header.kind == .reply, header.tag == tag else { return false }
            found = replyCode(IOCodec.decode(body))
            return true
        }
        return found
    }
    let proxy = IOWire.supervisorPeer
    let together = frame(.request, peer: proxy, tag: 1, XPCMessage.request(.hello))
        + frame(.request, peer: proxy, tag: 2, XPCMessage.request(.reloadHelpers))
        + frame(.peerGone, peer: 77, tag: 0, nil)
    check(together.withUnsafeBytes { writeFully(link, $0) }, "a reload and a frame behind it reach io in one write")
    check(code(ofReply: 2) == .operationFailed, "io stays as it is rather than lose what it had already read")
    let alone = frame(.request, peer: proxy, tag: 3, XPCMessage.request(.reloadHelpers))
    check(
        alone.withUnsafeBytes { writeFully(link, $0) } && code(ofReply: 3) == .success && kill(pid, 0) == 0,
        "and takes its binary when asked with nothing behind (still pid \(pid))",
    )
}

/// Those cut for the reload are gone from an io that stays as it was, too.
private func runRefusedReloadTest(ioBinary: String, in directory: String) {
    print("a reload into a binary that is not there")
    let program = directory + "/io"
    guard (try? FileManager.default.copyItem(atPath: ioBinary, toPath: program)) != nil,
          let supervisor = startSupervisor(program)
    else { return check(false, "an io for the check starts from a copy") }
    let device = attach(1, to: supervisor)
    _ = request(supervisor, from: device, .hello)
    let opened = request(supervisor, from: device, .openSession) { message in
        let command = xpc_array_create(nil, 0)
        for argument in ["/bin/sh", "-c", "exec cat"] {
            xpc_array_append_value(command, xpc_string_create(argument))
        }
        xpc_dictionary_set_value(message, iGhostVTWireKey.command, command)
        xpc_dictionary_set_string(message, iGhostVTWireKey.holder, "Phone")
    }
    let sessionID = opened.map { xpc_dictionary_get_uint64($0, iGhostVTWireKey.sessionID) } ?? 0
    unlink(program)
    let outcome = reload(supervisor, keeping: 0).outcome
    var refused = false
    if case .refused? = outcome {
        refused = true
    }
    check(sessionID > 0 && refused && device.wasCut, "it is refused, with the device that had a session cut (\(String(describing: outcome)))")
    let host = attach(2, to: supervisor)
    _ = request(supervisor, from: host, .hello)
    check(
        listedRow(supervisor, from: host, sessionID: sessionID)
            .map { xpc_dictionary_get_bool($0, iGhostVTWireKey.isAttached) } == false,
        "whose session no one is left attached to",
    )
    _ = request(supervisor, from: host, .closeSession) {
        xpc_dictionary_set_uint64($0, iGhostVTWireKey.sessionID, sessionID)
    }
    _ = waitUntil { listedRow(supervisor, from: host, sessionID: sessionID) == nil }
    _ = request(supervisor, from: host, .shutdown, timeout: 3)
    _ = waitUntil(3) { harnessQueue.sync { !supervisor.isRunning } }
}

private func runLateAnswerTest(standIn: String) {
    print("a reload io answers too late")
    guard let supervisor = startSupervisor(standIn) else { return }
    let first = attach(1, to: supervisor)
    let (outcome, took) = reload(supervisor, keeping: 1)
    check(isUnanswered(outcome) && took > 0.9 && took < 1.4, "it is left unanswered at its deadline (\(seconds(took)))")
    check(!first.wasCut, "with whoever asked still connected, to be told")
    check(
        replyCode(request(supervisor, from: first, .listSessions)) == .operationFailed,
        "and nothing sent to io until the reload is given up",
    )
    let beforeIdentity = harnessQueue.sync { supervisor.executableIdentity }
    harnessQueue.sync { supervisor.abandonReload(helperReloaded: false) }
    check(first.wasCut, "giving it up cuts whoever asked")
    check(
        harnessQueue.sync { supervisor.executableIdentity == beforeIdentity && !supervisor.isReloading },
        "giving up an unanswered reload keeps the earlier binary identity and clears isReloading",
    )

    _ = attach(2, to: supervisor)
    let (next, tookNext) = reload(supervisor, keeping: 2)
    check(
        isUnanswered(next) && tookNext > 0.9,
        "the answer to the first reload, arriving during the next, does not end that one (\(seconds(tookNext)))",
    )
    harnessQueue.sync { supervisor.abandonReload() }
    end(supervisor)
}

private func runKeptButGoneTest(standIn: String) {
    print("an io that is gone before the proxy follows it")
    guard let supervisor = startSupervisor(standIn) else { return }
    _ = attach(1, to: supervisor)
    guard case let .kept(kept)? = reload(supervisor, keeping: 1).outcome else {
        return check(false, "the stand-in answers the reload")
    }
    check(harnessQueue.sync { supervisor.holds(kept) }, "the io that answered is the one the proxy holds")
    kill(kept.pid, SIGKILL)
    check(
        waitUntil(6) { harnessQueue.sync { supervisor.isRunning && supervisor.childProcessID != kept.pid } },
        "it dies, and another is started",
    )
    let fresh = harnessQueue.sync { supervisor.childProcessID }
    check(!harnessQueue.sync { supervisor.holds(kept) }, "which is not the one to follow")
    harnessQueue.sync { supervisor.discardReloaded(kept) }
    usleep(300_000)
    check(
        kill(fresh, 0) == 0 && harnessQueue.sync { supervisor.childProcessID } == fresh,
        "and ending the one that answered leaves the new one alone (pid \(fresh))",
    )
    check(
        replyCode(request(supervisor, from: attach(2, to: supervisor), .hello)) == .success,
        "the proxy talks to io again",
    )
    end(supervisor)
}

private func runDiscardTest(standIn: String) {
    print("an io that took a binary nobody vouches for")
    guard let supervisor = startSupervisor(standIn) else { return }
    let peer = attach(1, to: supervisor)
    guard case let .kept(kept)? = reload(supervisor, keeping: 1).outcome else {
        return check(false, "the stand-in answers the reload")
    }
    check(!peer.wasCut, "whoever asked is still connected when the reload is answered")
    harnessQueue.sync { supervisor.discardReloaded(kept) }
    check(peer.wasCut, "ending it cuts them")
    check(!harnessQueue.sync { supervisor.isRunning }, "its link is closed before it is killed")
    check(waitUntil(6) { kill(kept.pid, 0) != 0 }, "it is ended (pid \(kept.pid))")
    check(
        waitUntil(6) { harnessQueue.sync { supervisor.isRunning && supervisor.childProcessID != kept.pid } },
        "and another started in its place",
    )
    end(supervisor)
}

private func runBrokenLinkTest(standIn: String) {
    print("a reload asked over a link that just broke")
    guard let supervisor = startSupervisor(standIn) else { return }
    let pid = harnessQueue.sync { supervisor.childProcessID }
    var outcome: IOSupervisor.Reload?
    var answeredAtOnce = false
    harnessQueue.sync {
        kill(pid, SIGKILL)
        // Held on the supervisor's queue so the write is what finds the link broken.
        usleep(300_000)
        supervisor.reload(keeping: 0) { outcome = $0 }
        answeredAtOnce = outcome != nil
    }
    var refused = false
    if case .refused? = outcome {
        refused = true
    }
    check(answeredAtOnce && refused, "it is refused before the call returns, not left for its deadline")
    check(
        waitUntil(6) { harnessQueue.sync { supervisor.isRunning && supervisor.childProcessID != pid } },
        "io is started again",
    )
    _ = attach(1, to: supervisor)
    var kept = false
    if case .kept? = reload(supervisor, keeping: 1).outcome {
        kept = true
    }
    check(kept, "and the next reload goes through")
    harnessQueue.sync { supervisor.abandonReload() }
    end(supervisor)
}

private func runClosedLinkResumeTest(ioBinary: String) {
    print("an io resuming over a proxy link that is already closed exits promptly")
    var pair: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return check(false, "socketpair opens") }
    let parentEnd = pair[0]
    let childEnd = pair[1]
    guard let file = HelperHandoff(replyTag: 1, sessions: []).write() else {
        close(parentEnd)
        close(childEnd)
        return check(false, "handoff file writes")
    }
    defer { close(file.descriptor) }
    // Clear CLOEXEC on the handoff descriptor and socket so the child inherits them cleanly.
    _ = fcntl(file.descriptor, F_SETFD, 0)
    _ = fcntl(childEnd, F_SETFD, 0)
    close(parentEnd)
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addinherit_np(&actions, childEnd)
    posix_spawn_file_actions_addinherit_np(&actions, file.descriptor)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(0x4000))
    let arguments = [ioBinary, IOWire.socketArgument, String(childEnd), IOWire.resumeArgument, file.argument]
    let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    let spawnStatus = posix_spawn(&pid, ioBinary, &actions, &attributes, argv, environ)
    close(childEnd)
    guard spawnStatus == 0 else { return check(false, "resuming io spawns (errno \(spawnStatus))") }
    var waitStatus: Int32 = 0
    let exited = waitUntil(3) { waitNoHang(pid, status: &waitStatus) > 0 }
    if !exited {
        kill(pid, SIGKILL)
        _ = waitpid(pid, &waitStatus, 0)
    }
    check(
        exited && waitStatus != 0,
        "io exits non-zero instead of hanging as an orphan (exited=\(exited), status=\(waitStatus))"
    )
}

func runReloadRaceTests() {
    runChannelFlushTest()
    runChannelCloseInHandlerTest()
    runServiceListenerTest()
    guard let ioBinary = ProcessInfo.processInfo.environment["IGHOSTVT_IO_BINARY"],
          let own = Bundle.main.executablePath
    else { return }
    runClosedLinkResumeTest(ioBinary: ioBinary)
    runTrailingInputTest(ioBinary: ioBinary)

    let directory = NSTemporaryDirectory() + standInDirectoryPrefix + "\(getpid())"
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: directory) }
    for name in ["late", "prompt"] {
        try? FileManager.default.createSymbolicLink(atPath: directory + "/" + name, withDestinationPath: own)
    }
    IOSupervisor.idleExitDelay = .seconds(3600)
    runRefusedReloadTest(ioBinary: ioBinary, in: directory)
    let patience = IOSupervisor.reloadTimeout
    IOSupervisor.reloadTimeout = .seconds(1)
    defer { IOSupervisor.reloadTimeout = patience }
    runLateAnswerTest(standIn: directory + "/late")
    runKeptButGoneTest(standIn: directory + "/prompt")
    runDiscardTest(standIn: directory + "/prompt")
    runBrokenLinkTest(standIn: directory + "/prompt")
}
