import Darwin
import Dispatch
import Foundation
import XPC

// In two halves: the second runs in the harness that took this one's place.

private let reloadStateArgument = "--reload-state"
private let reloadLineCount = 4000

private struct ReloadState: Codable {
    var failures: [String]
    var sessionID: UInt64
    var shellPID: Int32
    var ioPID: Int32
    var closingSessionID: UInt64
    var closingShellPID: Int32
    var deviceSessions: DeviceSessions
}

/// A device's own, by what happens to each once the reload cut it off.
private struct DeviceSessions: Codable {
    var returnedTo: UInt64
    var takenOver: UInt64
    var leftAlone: UInt64
}

private let reloadShell = """
echo shell-$$; while read -r line; do case "$line" in \
count) i=0; while [ $i -lt \(reloadLineCount) ]; do echo "n$i"; i=$((i+1)); done;; \
pid) echo "still-$$";; size) stty size;; quit) exit 3;; *) echo "got:$line";; esac; done
"""

private func write(_ text: String, to sessionID: UInt64, _ supervisor: IOSupervisor, from peer: HarnessPeer) {
    _ = request(supervisor, from: peer, .write) { message in
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
        setInput(message, text)
    }
}

private func attach(
    _ sessionID: UInt64,
    to peer: HarnessPeer,
    _ supervisor: IOSupervisor,
    holder: String? = nil,
    takeover: Bool = false,
) -> xpc_object_t? {
    request(supervisor, from: peer, .attachSession) { message in
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
        if let holder {
            xpc_dictionary_set_string(message, iGhostVTWireKey.holder, holder)
        }
        xpc_dictionary_set_bool(message, iGhostVTWireKey.takeover, takeover)
    }
}

private func openDeviceSession(_ supervisor: IOSupervisor, from peer: HarnessPeer) -> UInt64 {
    let opened = request(supervisor, from: peer, .openSession) { message in
        let command = xpc_array_create(nil, 0)
        for argument in ["/bin/sh", "-c", "exec cat"] {
            xpc_array_append_value(command, xpc_string_create(argument))
        }
        xpc_dictionary_set_value(message, iGhostVTWireKey.command, command)
        xpc_dictionary_set_string(message, iGhostVTWireKey.holder, "Phone")
    }
    return opened.map { xpc_dictionary_get_uint64($0, iGhostVTWireKey.sessionID) } ?? 0
}

private func unlinkedFile(holding contents: Data) -> Int32? {
    var template = Array((NSTemporaryDirectory() + "ighostvt-harness-handoff.XXXXXX").utf8CString)
    let descriptor = mkstemp(&template)
    guard descriptor >= 0 else { return nil }
    unlink(template)
    guard contents.withUnsafeBytes({ writeFully(descriptor, $0) }) else {
        close(descriptor)
        return nil
    }
    return descriptor
}

private func announcedShellPID(in output: String) -> Int32? {
    guard let marker = output.range(of: "shell-"),
          let lineEnd = output[marker.upperBound...].firstIndex(where: \.isNewline)
    else { return nil }
    return Int32(output[marker.upperBound ..< lineEnd])
}

private func argument(after flag: String) -> String? {
    let arguments = CommandLine.arguments
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func runHandoffFormatTest() {
    print("the handoff the first build wrote")
    let stored = Data(firstHandoffPropertyList.utf8)
    let digest = HelperHandoff.digest(of: stored)
    guard let descriptor = unlinkedFile(holding: stored),
          let handoff = HelperHandoff(reading: .init(descriptor: descriptor, digest: digest)),
          let session = handoff.sessions.first
    else {
        check(false, "it is still read")
        return
    }
    check(handoff.replyTag == 31 && handoff.sessions.count == 1, "it is still read, with the request it answers")
    let changed = Data(firstHandoffPropertyList.replacingOccurrences(of: "<integer>31<", with: "<integer>32<").utf8)
    let changedFile = unlinkedFile(holding: changed) ?? -1
    check(
        changed != stored && changedFile >= 0
            && HelperHandoff(reading: .init(descriptor: changedFile, digest: digest)) == nil,
        "one changed after it was written is not",
    )
    check(
        session.id == 7 && session.command == ["/bin/sh", "-c", "exec cat"] && session.columns == 100
            && session.rows == 30 && session.attributes == ["title": "kept"] && session.directory == "/private/tmp",
        "its session is named as it was",
    )
    check(
        session.master == 9 && session.child == 4242 && session.processName == "cat" && !session.isForegroundShell
            && session.unwrittenInput == Data("pending".utf8),
        "with its terminal, its child and the input not yet written",
    )
    let log = SessionOutputLog(resuming: session.output, capacity: 48)
    var replay = ""
    if case let .rebuilt(data, _) = log.replay(resumingFrom: nil) {
        replay = String(decoding: data, as: UTF8.self)
    }
    check(log.endOffset == 223, "its output log ends where it did")
    check(
        replay.contains("\u{1B}[?1049h")
            && replay.contains("\u{1B}[?2004h")
            && replay.hasSuffix("line 5 of a handed-over session\r\n"),
        "and replays from the terminal state it began in",
    )
}

func runDeviceReloadPolicyTest() {
    print("what a device's helpers reload into")
    let ownPath = RuntimeEnvironment.currentExecutablePath() ?? CommandLine.arguments[0]
    let writableByOthers = NSTemporaryDirectory() + "ighostvt-harness-helper-\(getpid())"
    FileManager.default.createFile(atPath: writableByOthers, contents: Data(), attributes: [.posixPermissions: 0o777])
    defer { unlink(writableByOthers) }
    check(
        DevicePeerPolicy.judgeReload(daemonPath: "/bin/sh", helperPath: "/bin/ls") == nil,
        "executables that only root can write are taken",
    )
    check(
        DevicePeerPolicy.judgeReload(daemonPath: "/bin/sh", helperPath: writableByOthers) != nil,
        "one that others can write is not",
    )
    check(
        DevicePeerPolicy.judgeReload(daemonPath: "/bin/sh", helperPath: "/bin") != nil,
        "nor is something that is no file",
    )
    check(DevicePeerPolicy.judgeRunning(getpid(), helperPath: ownPath) == nil, "a helper is known by the file it runs")
    check(DevicePeerPolicy.judgeRunning(getpid(), helperPath: "/bin/sh") != nil, "and is not taken for another")
}

func runReplaceRefusalTest() {
    print("a program that cannot be taken")
    var ends: [Int32] = [0, 0]
    guard pipe(&ends) == 0 else { return check(false, "a pipe opens") }
    defer { close(ends[0]) }
    _ = fcntl(ends[0], F_SETFD, FD_CLOEXEC)
    let missing = NSTemporaryDirectory() + "ighostvt-harness-no-such-program-\(getpid())"
    check(
        ProcessImage.replace(executablePath: missing, arguments: [missing], keeping: [ends[0]]) == ENOENT,
        "one that is not there leaves this process running",
    )
    check(fcntl(ends[0], F_GETFD) & FD_CLOEXEC != 0, "with the descriptor it was to keep close-on-exec again")
    close(ends[1])
    check(
        ProcessImage.replace(executablePath: missing, arguments: [missing], keeping: [ends[1]]) == EBADF,
        "and a descriptor to keep that is not open ends the attempt before any program is looked for",
    )
}

/// Returns only on failure.
func runReloadTest() {
    runHandoffFormatTest()
    runDeviceReloadPolicyTest()
    runReplaceRefusalTest()
    print("reload in place")
    guard let ioBinary = ProcessInfo.processInfo.environment["IGHOSTVT_IO_BINARY"] else { return }
    IOSupervisor.idleExitDelay = .seconds(3600)
    let supervisor = IOSupervisor(queue: harnessQueue, executablePath: ioBinary)
    var started = false
    harnessQueue.sync { started = (try? supervisor.start()) != nil }
    check(started, "a reload-test io spawns")
    guard started else { return }
    let ioPID = supervisor.childProcessID

    let peer = HarnessPeer(peerID: 1)
    peer.supervisor = supervisor
    harnessQueue.sync { supervisor.register(peer) }
    _ = request(supervisor, from: peer, .hello)
    check(
        replyCode(request(supervisor, from: peer, .reloadHelpers)) == .invalidRequest,
        "io takes a reload from the proxy alone, never from a peer",
    )

    let opened = request(supervisor, from: peer, .openSession) { message in
        let command = xpc_array_create(nil, 0)
        for argument in ["/bin/sh", "-c", reloadShell] {
            xpc_array_append_value(command, xpc_string_create(argument))
        }
        xpc_dictionary_set_value(message, iGhostVTWireKey.command, command)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.columns, 80)
        xpc_dictionary_set_uint64(message, iGhostVTWireKey.rows, 24)
    }
    let sessionID = opened.map { xpc_dictionary_get_uint64($0, iGhostVTWireKey.sessionID) } ?? 0
    check(replyCode(opened) == .success && sessionID > 0, "a session opens before the reload")
    var shellPID: Int32 = 0
    _ = waitUntil {
        shellPID = announcedShellPID(in: peer.output(of: sessionID)) ?? 0
        return shellPID > 0
    }
    check(shellPID > 0 && kill(shellPID, 0) == 0, "its shell is running (pid \(shellPID))")
    check(
        setAttributes(supervisor, from: peer, sessionID: sessionID, ["kept": "across"]) == .success,
        "the session takes an attribute",
    )
    check(
        replyCode(request(supervisor, from: peer, .resize) { message in
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.sessionID, sessionID)
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.columns, 100)
            xpc_dictionary_set_uint64(message, iGhostVTWireKey.rows, 30)
        }) == .success,
        "and a size",
    )

    let closing = request(supervisor, from: peer, .openSession) { message in
        let command = xpc_array_create(nil, 0)
        for argument in ["/bin/sh", "-c", "trap '' HUP; echo shell-$$; while :; do sleep 1; done"] {
            xpc_array_append_value(command, xpc_string_create(argument))
        }
        xpc_dictionary_set_value(message, iGhostVTWireKey.command, command)
    }
    let closingSessionID = closing.map { xpc_dictionary_get_uint64($0, iGhostVTWireKey.sessionID) } ?? 0
    var closingShellPID: Int32 = 0
    _ = waitUntil {
        closingShellPID = announcedShellPID(in: peer.output(of: closingSessionID)) ?? 0
        return closingShellPID > 0
    }
    check(
        closingShellPID > 0
            && replyCode(request(supervisor, from: peer, .closeSession) {
                xpc_dictionary_set_uint64($0, iGhostVTWireKey.sessionID, closingSessionID)
            }) == .success,
        "a second session, whose shell ignores SIGHUP, is closed right before the reload",
    )

    let device = HarnessPeer(peerID: 2)
    device.supervisor = supervisor
    harnessQueue.sync { supervisor.register(device) }
    _ = request(supervisor, from: device, .hello)
    let deviceSessions = DeviceSessions(
        returnedTo: openDeviceSession(supervisor, from: device),
        takenOver: openDeviceSession(supervisor, from: device),
        leftAlone: openDeviceSession(supervisor, from: device),
    )
    check(
        ![deviceSessions.returnedTo, deviceSessions.takenOver, deviceSessions.leftAlone].contains(0),
        "a device opens three of its own",
    )

    write("count\n", to: sessionID, supervisor, from: peer)
    let done = DispatchSemaphore(value: 0)
    var outcome: IOSupervisor.Reload?
    let noPeer: UInt64 = 0
    harnessQueue.async {
        supervisor.reload(keeping: noPeer) { result in
            outcome = result
            done.signal()
        }
    }
    check(done.wait(timeout: .now() + 20) == .success, "io answers the reload")
    guard case let .kept(kept)? = outcome else {
        check(false, "io took its binary again with the session held (\(String(describing: outcome)))")
        return
    }
    check(kept.pid == ioPID && kill(ioPID, 0) == 0, "io is the same process as before (pid \(ioPID))")
    check(peer.wasCut, "the peer attached before is cut, to attach again")
    check(
        replyCode(request(supervisor, from: peer, .listSessions)) == .operationFailed,
        "nothing more reaches io from this process once it reloaded",
    )

    let statePath = NSTemporaryDirectory() + "ighostvt-harness-reload-\(getpid()).json"
    let state = ReloadState(
        failures: failures,
        sessionID: sessionID,
        shellPID: shellPID,
        ioPID: ioPID,
        closingSessionID: closingSessionID,
        closingShellPID: closingShellPID,
        deviceSessions: deviceSessions,
    )
    guard let encoded = try? JSONEncoder().encode(state),
          (try? encoded.write(to: URL(fileURLWithPath: statePath))) != nil,
          let own = Bundle.main.executablePath
    else {
        check(false, "the test's first half is written down for its second")
        return
    }
    fflush(stdout)
    let failure = ProcessImage.replace(
        executablePath: own,
        arguments: [own, IOWire.adoptArgument, kept.argument, reloadStateArgument, statePath],
        keeping: [kept.descriptor],
    )
    check(false, "this process takes its binary again (\(String(cString: strerror(failure))))")
}

/// The reload cut the device's connection too, and the host's app, back first, asks for every session no one has.
private func checkDeviceSessionsKept(
    _ sessions: DeviceSessions,
    _ supervisor: IOSupervisor,
    host: HarnessPeer,
    watcher: HarnessPeer,
) {
    let returnedTo = sessions.returnedTo
    let row = listedRow(supervisor, from: host, sessionID: returnedTo)
    check(
        row.map { xpc_dictionary_get_bool($0, iGhostVTWireKey.isAttached) } == true
            && listedString(supervisor, from: host, sessionID: returnedTo, iGhostVTWireKey.holder) == "Phone",
        "a session a device had is still listed as its own",
    )
    let refused = attach(returnedTo, to: host, supervisor)
    check(
        replyCode(refused) == .sessionBusy
            && refused.flatMap { xpc_dictionary_get_string($0, iGhostVTWireKey.holder) }.map { String(cString: $0) } == "Phone",
        "the host's app does not get it by asking, and is told whose it is",
    )
    check(
        replyCode(attach(returnedTo, to: watcher, supervisor, holder: "Tablet")) == .sessionBusy,
        "nor does another device",
    )
    let device = HarnessPeer(peerID: 2)
    device.supervisor = supervisor
    harnessQueue.sync { supervisor.register(device) }
    _ = request(supervisor, from: device, .hello)
    check(
        replyCode(attach(returnedTo, to: device, supervisor, holder: "Phone")) == .success,
        "the device gets it back when it dials again",
    )
    check(
        replyCode(attach(sessions.takenOver, to: host, supervisor, takeover: true)) == .success,
        "a takeover takes one the device is not back for",
    )
}

private func checkDeviceSessionLetGo(
    _ sessions: DeviceSessions,
    _ supervisor: IOSupervisor,
    host: HarnessPeer,
    watcher: HarnessPeer,
) {
    let (returnedTo, leftAlone) = (sessions.returnedTo, sessions.leftAlone)
    check(
        waitUntil(40) { watcher.holders(of: .sessionReleased, sessionID: leftAlone) == ["Phone"] },
        "one the device never comes back for is let go of",
    )
    check(
        replyCode(attach(leftAlone, to: host, supervisor)) == .success,
        "and is then anyone's who asks",
    )
    check(
        watcher.holders(of: .sessionReleased, sessionID: returnedTo).isEmpty
            && listedString(supervisor, from: host, sessionID: returnedTo, iGhostVTWireKey.holder) == "Phone",
        "while the one it came back for stays its own",
    )
    for sessionID in [returnedTo, sessions.takenOver, leftAlone] {
        _ = request(supervisor, from: host, .closeSession) {
            xpc_dictionary_set_uint64($0, iGhostVTWireKey.sessionID, sessionID)
        }
    }
}

func finishReloadTestIfResumed() {
    guard let keptArgument = argument(after: IOWire.adoptArgument),
          let statePath = argument(after: reloadStateArgument)
    else { return }
    defer { finishHarness() }
    print("reload in place, after this process followed io")
    defer { unlink(statePath) }
    guard let stored = FileManager.default.contents(atPath: statePath),
          let state = try? JSONDecoder().decode(ReloadState.self, from: stored),
          let kept = IOSupervisor.Kept(argument: keptArgument),
          let ioBinary = ProcessInfo.processInfo.environment["IGHOSTVT_IO_BINARY"]
    else {
        check(false, "the first half's state is read back")
        return
    }
    failures = state.failures
    let sessionID = state.sessionID

    IOSupervisor.idleExitDelay = .seconds(3600)
    let supervisor = IOSupervisor(queue: harnessQueue, executablePath: ioBinary)
    var exited = false
    supervisor.onShutdownExit = { exited = true }
    var adopted = false
    harnessQueue.sync { adopted = (try? supervisor.adopt(kept)) != nil }
    check(adopted, "the proxy's new program takes io over on the descriptor it kept")
    guard adopted else { return }
    check(supervisor.childProcessID == state.ioPID, "io is still pid \(state.ioPID)")

    let peer = HarnessPeer(peerID: 1)
    peer.supervisor = supervisor
    harnessQueue.sync { supervisor.register(peer) }
    check(replyCode(request(supervisor, from: peer, .hello)) == .success, "io answers a peer of the new proxy")
    let watcher = HarnessPeer(peerID: 3)
    watcher.supervisor = supervisor
    harnessQueue.sync { supervisor.register(watcher) }
    _ = request(supervisor, from: watcher, .hello) {
        xpc_dictionary_set_bool($0, iGhostVTWireKey.watchSessions, true)
    }
    // First: the grace began as io resumed.
    checkDeviceSessionsKept(state.deviceSessions, supervisor, host: peer, watcher: watcher)
    let row = listedRow(supervisor, from: peer, sessionID: sessionID)
    check(row != nil, "the session is still listed under its id")
    check(attributes(in: row) == ["kept": "across"], "with its attribute")
    check(kill(state.shellPID, 0) == 0, "its shell never stopped (pid \(state.shellPID))")
    check(
        waitUntil(6) {
            listedRow(supervisor, from: peer, sessionID: state.closingSessionID) == nil
                && kill(state.closingShellPID, 0) != 0
        },
        "the session closed before the reload still ends, with its shell",
    )

    let attached = request(supervisor, from: peer, .attachSession, timeout: 10) {
        xpc_dictionary_set_uint64($0, iGhostVTWireKey.sessionID, sessionID)
    }
    check(replyCode(attached) == .success, "the session attaches again")
    let replay = dataText(attached)
    check(replay.contains("shell-\(state.shellPID)"), "the replay has what was printed before the reload")
    func numbers() -> [Int] {
        (replay + peer.output(of: sessionID)).split(whereSeparator: \.isNewline).compactMap { line in
            line.first == "n" ? Int(line.dropFirst()) : nil
        }
    }
    check(
        waitUntil(20) { numbers().last == reloadLineCount - 1 },
        "the output under way during the reload runs to its end",
    )
    check(numbers() == Array(0 ..< reloadLineCount), "with no line lost or repeated (\(numbers().count) lines)")

    write("pid\n", to: sessionID, supervisor, from: peer)
    check(
        waitUntil { peer.output(of: sessionID).contains("still-\(state.shellPID)") },
        "input reaches the same shell",
    )
    write("size\n", to: sessionID, supervisor, from: peer)
    check(waitUntil { peer.output(of: sessionID).contains("30 100") }, "the terminal kept its size")
    write("quit\n", to: sessionID, supervisor, from: peer)
    check(waitUntil { peer.exitCode(of: sessionID) == 3 }, "the shell's exit status is still collected (3)")

    checkDeviceSessionLetGo(state.deviceSessions, supervisor, host: peer, watcher: watcher)

    let next = request(supervisor, from: peer, .openSession) { message in
        let command = xpc_array_create(nil, 0)
        for argument in ["/bin/sh", "-c", "exit 0"] {
            xpc_array_append_value(command, xpc_string_create(argument))
        }
        xpc_dictionary_set_value(message, iGhostVTWireKey.command, command)
    }
    check(
        next.map { xpc_dictionary_get_uint64($0, iGhostVTWireKey.sessionID) } ?? 0 > sessionID,
        "a session opened afterwards gets a later id",
    )
    _ = waitUntil {
        request(supervisor, from: peer, .listSessions)
            .flatMap { xpc_dictionary_get_value($0, iGhostVTWireKey.sessions) }
            .map { xpc_array_get_count($0) } == 0
    }
    check(
        replyCode(request(supervisor, from: peer, .shutdown)) == .success,
        "shutdown with nothing held succeeds",
    )
    check(waitUntil { exited }, "the proxy still follows io's exit: io stayed its child")
}
