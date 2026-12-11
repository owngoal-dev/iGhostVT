import Darwin

/// Safe file/directory opening for root daemons touching user-owned paths (e.g. mobile's Logs):
/// walks directories one component at a time (following symlinks only inside root/self-private dirs)
/// and opens files with `O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC`, requiring a single-link regular file owned by `geteuid()`.
enum ConfinedFile {
    private static let maximumLinkHops = 16

    static func split(_ path: String) -> (directory: String, name: String)? {
        guard path.hasPrefix("/"), let slash = path.lastIndex(of: "/") else { return nil }
        let name = String(path[path.index(after: slash)...])
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let directory = String(path[..<slash])
        return (directory.isEmpty ? "/" : directory, name)
    }

    static func openDirectory(_ path: String) -> Int32 {
        guard path.hasPrefix("/") else { return -1 }
        var components = path.split(separator: "/").map(String.init)
        var current = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        var index = 0
        var hops = 0
        while current >= 0, index < components.count {
            let name = components[index]
            if name == "." {
                index += 1
                continue
            }
            var info = stat()
            if fstatat(current, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                guard errno == ENOENT, mkdirat(current, name, 0o755) == 0 || errno == EEXIST else {
                    close(current)
                    return -1
                }
            } else if info.st_mode & S_IFMT == S_IFLNK {
                hops += 1
                guard hops <= maximumLinkHops, isPrivate(current), let target = readLink(name, in: current) else {
                    close(current)
                    return -1
                }
                components = target.split(separator: "/").map(String.init) + components[(index + 1)...]
                index = 0
                if target.hasPrefix("/") {
                    close(current)
                    current = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                }
                continue
            }
            let next = openat(current, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(current)
            current = next
            index += 1
        }
        return current
    }

    static func open(_ name: String, in directory: Int32, flags: Int32, mode: mode_t = 0o644) -> Int32 {
        // `O_NONBLOCK` prevents a planted FIFO from hanging `openat`.
        let flags = flags | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        var descriptor = openat(directory, name, flags, mode)
        if descriptor >= 0, isOwnedPlainFile(descriptor) {
            return descriptor
        }
        let opened = descriptor >= 0
        if opened {
            close(descriptor)
        }
        // `ELOOP` = symlink, `ENXIO` = unread FIFO; only replace planted/unowned entries when creating.
        guard flags & O_CREAT != 0, opened || errno == ELOOP || errno == ENXIO else { return -1 }
        guard unlinkat(directory, name, 0) == 0 else { return -1 }
        descriptor = openat(directory, name, flags | O_EXCL, mode)
        guard descriptor >= 0 else { return -1 }
        guard isOwnedPlainFile(descriptor) else {
            close(descriptor)
            return -1
        }
        return descriptor
    }

    static func open(_ path: String, flags: Int32, mode: mode_t = 0o644) -> Int32 {
        guard let (directoryPath, name) = split(path) else { return -1 }
        let directory = openDirectory(directoryPath)
        guard directory >= 0 else { return -1 }
        defer { close(directory) }
        return open(name, in: directory, flags: flags, mode: mode)
    }

    /// True when only root or `geteuid()` can modify entries in `directory`.
    static func isPrivate(_ directory: Int32) -> Bool {
        var info = stat()
        guard fstat(directory, &info) == 0 else { return false }
        return (info.st_uid == 0 || info.st_uid == geteuid()) && info.st_mode & (S_IWGRP | S_IWOTH) == 0
    }

    private static func isOwnedPlainFile(_ descriptor: Int32) -> Bool {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 && info.st_uid == geteuid()
    }

    private static func readLink(_ name: String, in directory: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlinkat(directory, name, &buffer, buffer.count - 1)
        guard length > 0 else { return nil }
        buffer[length] = 0
        return String(cString: buffer)
    }
}
