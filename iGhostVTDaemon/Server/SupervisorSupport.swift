import Darwin
import Dispatch

/// Confined boolean switch backed by the presence of a file in a root/user-private directory.
struct FlagFile {
    private let directoryPath: String?
    private let name: String
    private let logPrefix: String

    init(macName: String, devicePath: String, logPrefix: String) {
        #if os(macOS)
            let log = iGhostVTProtocol.daemonLogPath
            let directory = String(log[..<(log.lastIndex(of: "/") ?? log.startIndex)])
            let path = "\(directory)/\(macName)"
        #else
            let path = RuntimeEnvironment.resolve(RuntimeEnvironment.bootstrapPath(devicePath))
        #endif
        let parts = ConfinedFile.split(path)
        directoryPath = parts?.directory
        name = parts?.name ?? ""
        self.logPrefix = logPrefix
    }

    var isEnabled: Bool {
        guard let directory = openDirectory() else { return false }
        defer { close(directory) }
        var info = stat()
        return fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0
    }

    func setEnabled(_ enabled: Bool) {
        guard let directory = openDirectory() else { return }
        defer { close(directory) }
        if enabled {
            let descriptor = ConfinedFile.open(name, in: directory, flags: O_WRONLY | O_CREAT)
            if descriptor >= 0 {
                close(descriptor)
            }
        } else {
            unlinkat(directory, name, 0)
        }
    }

    private func openDirectory() -> Int32? {
        guard let directoryPath else { return nil }
        let directory = ConfinedFile.openDirectory(directoryPath)
        guard directory >= 0 else { return nil }
        guard ConfinedFile.isPrivate(directory) else {
            close(directory)
            DaemonFileLog.log("\(logPrefix): \(directoryPath) is writable by others, so the switch reads off")
            return nil
        }
        return directory
    }
}

/// Spawns `ighostvtd` child helpers with `POSIX_SPAWN_CLOEXEC_DEFAULT` and open fds 0...2 inherited.
enum ChildLauncher {
    /// Apple's `POSIX_SPAWN_CLOEXEC_DEFAULT` (not surfaced in the iOS Swift overlay).
    private static let closeOnExecByDefault: Int16 = 0x4000

    static func spawn(
        executablePath: String,
        arguments: [String],
        childSocket: Int32? = nil,
        logPrefix: String,
    ) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for descriptor: Int32 in 0 ... 2 where fcntl(descriptor, F_GETFD) >= 0 {
            posix_spawn_file_actions_addinherit_np(&actions, descriptor)
        }
        if let childSocket {
            posix_spawn_file_actions_adddup2(&actions, childSocket, IOWire.socketDescriptor)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, closeOnExecByDefault)

        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, executablePath, &actions, &attributes, argv, environ)
        guard status == 0 else {
            DaemonFileLog.log("\(logPrefix) spawn of \(executablePath) failed: \(String(cString: strerror(status)))")
            return nil
        }
        return pid
    }

    static func end(_ children: [pid_t]) {
        var left = children.filter { $0 > 0 }
        for pid in left {
            kill(pid, SIGTERM)
        }
        reap(&left, within: .seconds(1))
        for pid in left {
            kill(pid, SIGKILL)
        }
        reap(&left, within: .milliseconds(500))
    }

    private static let reapPollMicroseconds: useconds_t = 20000

    private static func reap(_ children: inout [pid_t], within grace: DispatchTimeInterval) {
        let deadline = DispatchTime.now() + grace
        while !children.isEmpty {
            children.removeAll { pid in
                var status: Int32 = 0
                return waitNoHang(pid, status: &status) != 0
            }
            if children.isEmpty || DispatchTime.now() >= deadline {
                return
            }
            usleep(reapPollMicroseconds)
        }
    }

    static func spawnWithSocket(
        executablePath: String,
        extraArguments: [String] = [],
        logPrefix: String,
    ) throws -> (pid: pid_t, parentDescriptor: Int32) {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
            throw iGhostVTDaemonError.transportFailure
        }
        let parentEnd = pair[0]
        let childEnd = pair[1]
        let arguments = [executablePath, IOWire.socketArgument, String(IOWire.socketDescriptor)] + extraArguments
        let pid = spawn(
            executablePath: executablePath,
            arguments: arguments,
            childSocket: childEnd,
            logPrefix: logPrefix
        )
        close(childEnd)
        guard let pid else {
            close(parentEnd)
            throw iGhostVTDaemonError.transportFailure
        }
        return (pid, parentEnd)
    }
}
