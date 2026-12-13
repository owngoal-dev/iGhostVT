import Darwin

enum ProcessImage {
    /// `POSIX_SPAWN_SETEXEC`, `POSIX_SPAWN_CLOEXEC_DEFAULT`: not in the iOS Swift overlay.
    private static let replacesCaller: Int32 = 0x0040
    private static let closeOnExecByDefault: Int32 = 0x4000

    /// Returns only on failure, with the error.
    static func replace(executablePath: String, arguments: [String], keeping descriptors: [Int32]) -> Int32 {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        var originalFlags: [(descriptor: Int32, flags: Int32)] = []
        for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] + descriptors {
            let flags = fcntl(descriptor, F_GETFD)
            guard flags >= 0 else { continue }
            posix_spawn_file_actions_addinherit_np(&actions, descriptor)
            // Replacing the caller closes close-on-exec descriptors before it reads the actions.
            if flags & FD_CLOEXEC != 0 {
                originalFlags.append((descriptor, flags))
                _ = fcntl(descriptor, F_SETFD, flags & ~FD_CLOEXEC)
            }
        }
        defer {
            for entry in originalFlags {
                _ = fcntl(entry.descriptor, F_SETFD, entry.flags)
            }
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // A dispatch worker's signal mask would otherwise become the new program's.
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setflags(&attributes, Int16(replacesCaller | closeOnExecByDefault | POSIX_SPAWN_SETSIGMASK))

        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }
        return posix_spawn(nil, executablePath, &actions, &attributes, argv, environ)
    }

    struct Identity: Equatable {
        private let device: dev_t
        private let inode: ino_t
        private let size: off_t
        private let modified: timespec

        init?(path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec
        }

        static func == (lhs: Identity, rhs: Identity) -> Bool {
            lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.size == rhs.size
                && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
        }
    }
}
