import Darwin
import Dispatch
import Foundation

/// One pseudo-terminal and its spawned shell/command process.
final class PTYSession {
    typealias OutputHandler = (UInt64, Data) -> Void
    typealias ExitHandler = (UInt64, Int32) -> Void
    typealias ForegroundHandler = (PTYSession) -> Void

    let id: UInt64
    let command: [String]
    private(set) var columns: UInt16
    private(set) var rows: UInt16
    private(set) var isAlive = true

    /// Opaque per-session client attributes (`setSessionAttributes`), bounded at the wire layer.
    var attributes: [String: String] = [:]

    private var output = SessionOutputLog()

    private let queue: DispatchQueue
    private let master: Int32
    private let childPID: pid_t
    private var readSource: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?
    private var isOutputPaused = false

    /// Unread input queued behind XNU's ~1 KiB PTY input buffer (`TTYHOG - 2`) so large pastes are not truncated.
    private var pendingInput: [UInt8] = []
    private var pendingInputOffset = 0
    private var refusedPaste: UInt64 = 0
    private var writeSource = ManagedWriteSource()

    private static let retainedInputCapacity = 64 * 1024

    private var onOutput: OutputHandler?
    private var onExit: ExitHandler?
    private var onForegroundChange: ForegroundHandler?

    private(set) var foregroundProcessName: String
    /// True when the foreground pgrp equals `childPID` (shell at prompt / background jobs only).
    private(set) var isForegroundShell = true
    private var processNamePoll: DispatchSourceTimer?
    private var lastProcessNameCheck = DispatchTime(uptimeNanoseconds: 0)

    private(set) var reportedDirectory: String?
    private var lastDirectoryCheck = DispatchTime(uptimeNanoseconds: 0)

    private static let directoryPollInterval: UInt64 = NSEC_PER_SEC
    private static let processNamePollInterval: DispatchTimeInterval = .milliseconds(500)
    private static let processNameDrainInterval: UInt64 = 200 * NSEC_PER_MSEC

    // Plain Int32 constants for async-signal-safe child failure reporting across the spawn pipe.
    private static let stepChownTTY: Int32 = 1
    private static let stepDropPrivileges: Int32 = 2
    private static let stepExec: Int32 = 3

    private static func systemMessage(_ code: Int32) -> String {
        String(cString: strerror(code))
    }

    private static func processPath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let length = buffer.withUnsafeMutableBytes {
            ighostvtProcPIDPath(pid, $0.baseAddress!, UInt32($0.count))
        }
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// True if child wrote `(step, errno)` before `_exit`; false on `FD_CLOEXEC` EOF after `execve`.
    /// On kernel shims where guest `execve` does not close `FD_CLOEXEC` descriptors, also finishes
    /// once the PTY master becomes readable, the child's image path changes, or a bounded wait
    /// elapses while the child stays alive.
    private static func readReport(
        from descriptor: Int32,
        master: Int32,
        childPID: pid_t,
        ownPath: String?,
        into buffer: UnsafeMutablePointer<Int32>,
    ) -> Bool {
        let wanted = MemoryLayout<Int32>.size * 2
        var total = 0
        let deadline = DispatchTime.now().uptimeNanoseconds + 500_000_000
        while total < wanted {
            var fds = [
                pollfd(fd: descriptor, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0),
                pollfd(fd: master, events: Int16(POLLIN), revents: 0),
            ]
            let ready = poll(&fds, nfds_t(fds.count), 20)
            if ready < 0 {
                if errno == EINTR {
                    continue
                }
                break
            }
            if fds[0].revents & Int16(POLLIN) != 0 {
                let count = read(
                    descriptor,
                    UnsafeMutableRawPointer(buffer).advanced(by: total),
                    wanted - total,
                )
                if count > 0 {
                    total += count
                    continue
                }
                if count < 0, errno == EINTR {
                    continue
                }
                break
            }
            if fds[0].revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 {
                break
            }
            guard total == 0 else { continue }
            let masterReadable = fds[1].revents & Int16(POLLIN) != 0
            let imageChanged: Bool = if let ownPath, let childPath = processPath(pid: childPID) {
                childPath != ownPath
            } else {
                false
            }
            let timedOut: Bool = if DispatchTime.now().uptimeNanoseconds >= deadline {
                {
                    var status: Int32 = 0
                    return waitpid(childPID, &status, WNOHANG) == 0
                }()
            } else {
                false
            }
            if masterReadable || imageChanged || timedOut {
                var check = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                if poll(&check, 1, 0) > 0, check.revents & Int16(POLLIN) != 0 {
                    continue
                }
                break
            }
        }
        return total == wanted
    }

    private static func describeChildFailure(
        step: Int32,
        code: Int32,
        executable: String,
    ) -> String {
        switch step {
        case stepExec:
            "Unable to run \(executable) (\(systemMessage(code))). Check the default shell in Settings."
        case stepChownTTY:
            "Unable to set up the terminal for your account (\(systemMessage(code))). Try again."
        default:
            "Unable to start the terminal for your account (\(systemMessage(code))). Try again."
        }
    }

    /// Pre-allocated before `forkpty`: only async-signal-safe syscalls are valid between fork and exec.
    private static func makeCStringArray(_ values: [String]) -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> {
        let array = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(
            capacity: values.count + 1,
        )
        for (index, value) in values.enumerated() {
            array[index] = strdup(value)
        }
        array[values.count] = nil
        return array
    }

    private static func freeCStringArray(
        _ array: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
        count: Int,
    ) {
        for index in 0 ..< count {
            free(array[index])
        }
        array.deallocate()
    }

    init(
        id: UInt64,
        command: [String],
        environment: [String: String],
        columns: UInt16,
        rows: UInt16,
        credentials: ShellLaunch.Credentials? = nil,
        workingDirectory: String? = nil,
        fallbackWorkingDirectory: String? = nil,
        queue: DispatchQueue,
    ) throws {
        guard let executable = command.first, !executable.isEmpty else {
            throw iGhostVTFailure(
                .spawnFailed,
                "This terminal has no command to run. Check the default shell in Settings.",
            )
        }

        self.id = id
        self.command = command
        self.columns = columns
        self.rows = rows
        self.queue = queue
        foregroundProcessName = (executable as NSString).lastPathComponent

        let environmentStrings = environment.map { "\($0.key)=\($0.value)" }.sorted()
        let argv = Self.makeCStringArray(command)
        let envp = Self.makeCStringArray(environmentStrings)
        let directory: UnsafeMutablePointer<CChar>? = workingDirectory.flatMap { strdup($0) }
        let fallbackDirectory: UnsafeMutablePointer<CChar>? = fallbackWorkingDirectory.flatMap { strdup($0) }
        let executablePath = strdup(executable)
        defer {
            Self.freeCStringArray(argv, count: command.count)
            Self.freeCStringArray(envp, count: environmentStrings.count)
            free(directory)
            free(fallbackDirectory)
            free(executablePath)
        }

        var size = winsize(
            ws_row: rows,
            ws_col: columns,
            ws_xpixel: 0,
            ws_ypixel: 0,
        )
        var supplementaryGroups: [gid_t] = credentials.map { [$0.gid] } ?? []
        var movedToDirectory = false

        var reportDescriptors: [Int32] = [-1, -1]
        guard pipe(&reportDescriptors) == 0 else {
            throw iGhostVTFailure(
                .spawnFailed,
                "Unable to start the terminal. Try again.",
            )
        }
        let reportRead = reportDescriptors[0]
        let reportWrite = reportDescriptors[1]
        _ = fcntl(reportWrite, F_SETFD, FD_CLOEXEC)
        let report = UnsafeMutablePointer<Int32>.allocate(capacity: 2)
        defer { report.deallocate() }

        let ownPath = Self.processPath(pid: getpid())
        var masterDescriptor: Int32 = -1
        let pid = ighostvtForkPTY(&masterDescriptor, nil, nil, &size)
        if pid == 0 {
            // Async-signal-safe syscalls only; `_exit` avoids running parent atexit handlers.
            close(reportRead)
            let tableSize = getdtablesize()
            var descriptor: Int32 = 3
            while descriptor < tableSize {
                if descriptor != reportWrite {
                    close(descriptor)
                }
                descriptor += 1
            }
            func fail(_ step: Int32) -> Never {
                report[0] = step
                report[1] = errno
                _ = Darwin.write(reportWrite, report, MemoryLayout<Int32>.size * 2)
                _exit(step == Self.stepExec ? 127 : 126)
            }
            if let credentials {
                // Drop groups before uid; any failure is fatal so we never exec as root.
                if fchown(STDIN_FILENO, credentials.uid, credentials.gid) != 0 {
                    fail(Self.stepChownTTY)
                }
                _ = fchmod(STDIN_FILENO, 0o620)
                if setgroups(1, &supplementaryGroups) != 0 {
                    fail(Self.stepDropPrivileges)
                }
                if setgid(credentials.gid) != 0 {
                    fail(Self.stepDropPrivileges)
                }
                if setuid(credentials.uid) != 0 {
                    fail(Self.stepDropPrivileges)
                }
                if getuid() != credentials.uid || geteuid() != credentials.uid {
                    fail(Self.stepDropPrivileges)
                }
            }
            if let directory {
                movedToDirectory = chdir(directory) == 0
            }
            if !movedToDirectory, let fallbackDirectory {
                _ = chdir(fallbackDirectory)
            }
            // Restore SIGPIPE and clear dispatch worker thread's signal mask (both survive execve).
            signal(SIGPIPE, SIG_DFL)
            var unblocked: sigset_t = 0
            sigprocmask(SIG_SETMASK, &unblocked, nil)
            execve(executablePath, argv, envp)
            fail(Self.stepExec)
        }
        close(reportWrite)
        guard pid > 0, masterDescriptor >= 0 else {
            close(reportRead)
            throw iGhostVTFailure(.spawnFailed, "Unable to start the terminal. Try again.")
        }
        let reported = Self.readReport(
            from: reportRead,
            master: masterDescriptor,
            childPID: pid,
            ownPath: ownPath,
            into: report,
        )
        close(reportRead)
        if reported {
            var status: Int32 = 0
            _ = waitpid(pid, &status, 0)
            close(masterDescriptor)
            throw iGhostVTFailure(
                .spawnFailed,
                Self.describeChildFailure(
                    step: report[0],
                    code: report[1],
                    executable: executable,
                ),
            )
        }

        master = masterDescriptor
        childPID = pid
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL, 0) | O_NONBLOCK)
    }

    struct Handoff: Codable {
        var id: UInt64
        var command: [String]
        var columns: UInt16
        var rows: UInt16
        var attributes: [String: String]
        var master: Int32
        var child: Int32
        var processName: String
        var isForegroundShell: Bool
        var directory: String?
        var unwrittenInput: Data
        var output: SessionOutputLog.Handoff
        var isClosing: Bool?
        var holder: String?
    }

    var handoff: Handoff {
        Handoff(
            id: id,
            command: command,
            columns: columns,
            rows: rows,
            attributes: attributes,
            master: master,
            child: childPID,
            processName: foregroundProcessName,
            isForegroundShell: isForegroundShell,
            directory: reportedDirectory,
            unwrittenInput: Data(pendingInput[pendingInputOffset...]),
            output: output.handoff,
        )
    }

    init?(resuming handoff: Handoff, queue: DispatchQueue) {
        guard handoff.child > 1, handoff.master > STDERR_FILENO, isatty(handoff.master) == 1 else {
            if handoff.master > STDERR_FILENO, fcntl(handoff.master, F_GETFD) >= 0 {
                close(handoff.master)
            }
            if handoff.child > 1, kill(handoff.child, SIGHUP) == 0 {
                Self.reapRejected(handoff.child, on: queue)
            }
            return nil
        }
        id = handoff.id
        command = handoff.command
        columns = handoff.columns
        rows = handoff.rows
        attributes = handoff.attributes
        self.queue = queue
        master = handoff.master
        childPID = handoff.child
        foregroundProcessName = handoff.processName
        isForegroundShell = handoff.isForegroundShell
        reportedDirectory = handoff.directory
        output = SessionOutputLog(resuming: handoff.output) {
            DaemonFileLog.log(
                "session \(handoff.id): its terminal state did not read back; replays start from the kept output alone"
            )
        }
        pendingInput = Array(handoff.unwrittenInput)
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL, 0) | O_NONBLOCK)
    }

    func start(
        onOutput: @escaping OutputHandler,
        onExit: @escaping ExitHandler,
        onForegroundChange: ForegroundHandler? = nil,
    ) {
        self.onOutput = onOutput
        self.onExit = onExit
        self.onForegroundChange = onForegroundChange

        let readSource = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        readSource.setEventHandler { [weak self] in
            self?.drainAvailableOutput()
        }
        self.readSource = readSource
        readSource.activate()

        let exitSource = DispatchSource.makeProcessSource(
            identifier: childPID,
            eventMask: .exit,
            queue: queue,
        )
        // Poll instead of one-shot reap: XNU posts NOTE_EXIT before marking the process SZOMB/sending SIGCHLD.
        exitSource.setEventHandler { [weak self] in
            self?.pollUntilReaped()
        }
        self.exitSource = exitSource
        exitSource.activate()

        let namePoll = DispatchSource.makeTimerSource(queue: queue)
        namePoll.schedule(
            deadline: .now() + Self.processNamePollInterval,
            repeating: Self.processNamePollInterval,
        )
        namePoll.setEventHandler { [weak self] in
            self?.refreshForegroundProcessName()
        }
        processNamePoll = namePoll
        namePoll.activate()

        if pendingInputByteCount > 0 {
            writeSource.arm(descriptor: master, queue: queue) { [weak self] in
                self?.flushPendingInput()
            }
        }

        // Catch fast children that exited before `exitSource` registered.
        queue.async { [weak self] in
            self?.reapIfExited()
        }
    }

    /// Non-blocking write to the PTY; returns false when unread backlog exceeds the cap (and rejects remaining chunks of the same `paste`).
    @discardableResult
    func write(_ data: Data, paste: UInt64 = 0) -> Bool {
        guard isAlive, !data.isEmpty else { return true }
        guard paste == 0 || paste != refusedPaste else { return false }
        guard pendingInputByteCount + data.count <= iGhostVTProtocol.sessionPendingInputByteCount else {
            if paste != 0 {
                refusedPaste = paste
            }
            return false
        }
        if pendingInputByteCount == 0 {
            switch data.withUnsafeBytes({ writeAvailable(master, $0) }) {
            case let .wrote(count) where count == data.count:
                return true
            case let .wrote(count):
                pendingInput.append(contentsOf: data[(data.startIndex + count)...])
            case .wouldBlock:
                pendingInput.append(contentsOf: data)
            case .failed:
                return true
            }
        } else {
            pendingInput.append(contentsOf: data)
        }
        writeSource.arm(descriptor: master, queue: queue) { [weak self] in
            self?.flushPendingInput()
        }
        return true
    }

    var pendingInputByteCount: Int {
        pendingInput.count - pendingInputOffset
    }

    private func flushPendingInput() {
        while pendingInputByteCount > 0 {
            let outcome = pendingInput.withUnsafeBytes { bytes in
                writeAvailable(master, UnsafeRawBufferPointer(rebasing: bytes[pendingInputOffset...]))
            }
            switch outcome {
            case let .wrote(count):
                pendingInputOffset += count
            case .wouldBlock:
                compactConsumedPrefix(&pendingInput, offset: &pendingInputOffset)
                return
            case .failed:
                discardPendingInput()
                return
            }
        }
        discardPendingInput()
    }

    private func discardPendingInput() {
        pendingInput.removeAll(
            keepingCapacity: pendingInput.capacity <= Self.retainedInputCapacity,
        )
        pendingInputOffset = 0
        writeSource.disarm()
    }

    private func stopWriting() {
        pendingInput = []
        pendingInputOffset = 0
        writeSource.cancel()
    }

    func resize(columns: UInt16, rows: UInt16) {
        guard isAlive else { return }
        self.columns = columns
        self.rows = rows
        var size = winsize(ws_row: rows, ws_col: columns, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &size)
    }

    /// Sends `SIGWINCH` to the foreground pgrp so diff-rendering TUIs repaint after an attach replay.
    func redrawForeground() {
        guard isAlive else { return }
        let processGroup = tcgetpgrp(master)
        guard processGroup > 0 else { return }
        _ = kill(-processGroup, SIGWINCH)
    }

    func replayData() -> Data {
        output.rawTail
    }

    func replay(resumingFrom offset: UInt64?) -> SessionOutputLog.Replay {
        output.replay(resumingFrom: offset)
    }

    var outputOffset: UInt64 {
        output.endOffset
    }

    /// Used by harness memory-bound checks.
    var replayStorageByteCount: Int {
        output.storageByteCount
    }

    func setOutputPaused(_ paused: Bool) {
        guard paused != isOutputPaused else { return }
        isOutputPaused = paused
        guard let readSource else { return }
        if paused {
            readSource.suspend()
        } else {
            readSource.resume()
        }
    }

    private func stopReading() {
        guard let readSource else { return }
        if isOutputPaused {
            readSource.resume()
            isOutputPaused = false
        }
        readSource.cancel()
        self.readSource = nil
    }

    func terminate() {
        guard isAlive else { return }
        kill(childPID, SIGHUP)
    }

    func invalidate() {
        stopReading()
        stopWriting()
        exitSource?.cancel()
        exitSource = nil
        processNamePoll?.cancel()
        processNamePoll = nil
        onOutput = nil
        onExit = nil
        onForegroundChange = nil
        output = SessionOutputLog()
        if isAlive {
            kill(childPID, SIGKILL)
            isAlive = false
            // Never block the control queue in `waitpid`; poll with WNOHANG instead.
            Self.reapWithoutBlocking(childPID, on: queue)
        }
        close(master)
    }

    private static func reapWithoutBlocking(
        _ pid: pid_t,
        on queue: DispatchQueue,
        attempt: Int = 0,
    ) {
        var status: Int32 = 0
        guard waitNoHang(pid, status: &status) == 0 else { return }
        guard attempt < 25 else {
            DaemonFileLog.log("child \(pid) not reapable after SIGKILL, leaving it")
            return
        }
        queue.asyncAfter(deadline: .now() + 0.2) {
            reapWithoutBlocking(pid, on: queue, attempt: attempt + 1)
        }
    }

    // MARK: - Internals

    private var hasLoggedFirstOutput = false
    /// Coalesce up to 16 KiB per delivery (Darwin PTYs yield ~1 KiB per `read`).
    private static let outputDeliveryByteCount = 16 * 1024

    private func drainAvailableOutput() {
        var buffer = [UInt8](repeating: 0, count: Self.outputDeliveryByteCount)
        var filled = 0
        func deliver() {
            guard filled > 0 else { return }
            let data = Data(buffer[0 ..< filled])
            filled = 0
            if !hasLoggedFirstOutput {
                hasLoggedFirstOutput = true
                DaemonFileLog.log("session \(id) first output, \(data.count) byte(s)")
            }
            output.append(data)
            onOutput?(id, data)
            refreshForegroundProcessNameIfDue()
        }
        while true {
            let count = buffer.withUnsafeMutableBytes { destination -> Int in
                guard let base = destination.baseAddress else { return -1 }
                return read(master, base + filled, destination.count - filled)
            }
            if count > 0 {
                filled += count
                if filled == buffer.count {
                    deliver()
                }
                continue
            }
            if count < 0, errno == EINTR {
                continue
            }
            deliver()
            if count == 0 {
                stopReading()
                pollUntilReaped()
            }
            return
        }
    }

    private func refreshForegroundProcessNameIfDue() {
        let now = DispatchTime.now()
        let elapsed = now.elapsedNanoseconds(since: lastProcessNameCheck)
        guard elapsed >= Self.processNameDrainInterval else { return }
        lastProcessNameCheck = now
        refreshForegroundProcessName()
    }

    private func refreshForegroundProcessName() {
        guard isAlive else { return }
        let processGroup = tcgetpgrp(master)
        guard processGroup > 0 else { return }
        let isShell = processGroup == childPID
        var buffer = [CChar](repeating: 0, count: 128)
        let length = buffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return 0 }
            return ighostvtProcName(processGroup, base, UInt32(raw.count))
        }
        var name = foregroundProcessName
        if length > 0 {
            let resolved = buffer.withUnsafeBufferPointer { pointer -> String in
                guard let base = pointer.baseAddress else { return "" }
                return String(cString: base)
            }
            if !resolved.isEmpty {
                name = resolved
            }
        }
        let returnedToPrompt = isShell && !isForegroundShell
        let movedDirectory = refreshDirectory(isShellInForeground: isShell, force: returnedToPrompt)
        guard name != foregroundProcessName || isShell != isForegroundShell || movedDirectory else {
            return
        }
        foregroundProcessName = name
        isForegroundShell = isShell
        onForegroundChange?(self)
    }

    private func refreshDirectory(isShellInForeground: Bool, force: Bool) -> Bool {
        guard isShellInForeground else { return false }
        let now = DispatchTime.now()
        let elapsed = now.elapsedNanoseconds(since: lastDirectoryCheck)
        guard force || elapsed >= Self.directoryPollInterval else { return false }
        lastDirectoryCheck = now
        let directory = currentDirectory
        guard let directory, directory != reportedDirectory else { return false }
        reportedDirectory = directory
        return true
    }

    /// Shell's current directory from the kernel (not foreground jobs), in syscall spelling.
    var currentDirectory: String? {
        guard isAlive else { return nil }
        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: ProcVnodePathInfo.size,
            alignment: MemoryLayout<UInt64>.alignment,
        )
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: ProcVnodePathInfo.size)
        let filled = ighostvtProcPIDInfo(
            childPID,
            ProcVnodePathInfo.flavor,
            0,
            buffer,
            Int32(ProcVnodePathInfo.size),
        )
        guard filled == Int32(ProcVnodePathInfo.size) else { return nil }
        let pathStart = buffer.advanced(by: ProcVnodePathInfo.currentDirectoryPathOffset)
        let bytes = UnsafeRawBufferPointer(start: pathStart, count: ProcVnodePathInfo.pathLength)
        let length = bytes.firstIndex(of: 0) ?? ProcVnodePathInfo.pathLength
        let path = String(decoding: bytes.prefix(length), as: UTF8.self)
        return path.hasPrefix("/") ? path : nil
    }

    private func pollUntilReaped(attempt: Int = 0) {
        guard isAlive else { return }
        reapIfExited()
        guard isAlive else { return }
        guard attempt < 25 else {
            // Teardown past 500 ms is caught by `SessionRegistry`'s SIGCHLD sweep.
            DaemonFileLog.log(
                "session \(id) child \(childPID) not reapable 500ms after its exit notice; leaving it to SIGCHLD",
            )
            return
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
            self?.pollUntilReaped(attempt: attempt + 1)
        }
    }

    func reapIfExited() {
        guard isAlive else { return }
        var status: Int32 = 0
        let result = waitNoHang(childPID, status: &status)
        guard result != 0 else { return }
        isAlive = false
        let exitCode = decodeExitStatus(status, waitResult: result)
        // Flush final output before reporting exit.
        drainAvailableOutput()
        onExit?(id, exitCode)
    }

    private static func reapRejected(_ pid: pid_t, on queue: DispatchQueue, attempt: Int = 0) {
        var status: Int32 = 0
        guard waitNoHang(pid, status: &status) == 0, attempt < 25 else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(20)) {
            reapRejected(pid, on: queue, attempt: attempt + 1)
        }
    }

    deinit {
        stopReading()
        writeSource.cancel()
        exitSource?.cancel()
        processNamePoll?.cancel()
    }
}
