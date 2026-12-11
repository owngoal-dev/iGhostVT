import Darwin
import Dispatch

/// On-disk daemon log shared by `ighostvtd` and `ighostvtd-io`.
/// No Foundation: `ighostvtd` runs under a 6 MB jetsam cap and `DateFormatter` drags in ICU.
/// Keep line format in sync with `LogReader.parseDaemonLine`.
enum DaemonFileLog {
    /// Override for `make harness` so host tests do not write into the user's live daemon log.
    static let pathOverrideVariable = "IGHOSTVT_DAEMON_LOG"

    private static let path: String = {
        if let override = getenv(pathOverrideVariable), override.pointee != 0 {
            return String(cString: override)
        }
        return iGhostVTProtocol.daemonLogPath
    }()

    private static let location = ConfinedFile.split(path)
    private static let rotateAtBytes = 512 * 1024
    private static let queue = DispatchQueue(
        label: "wiki.qaq.ighostvt.daemon.filelog",
        qos: .utility,
    )
    private static let processName = String(cString: getprogname())

    static func log(_ message: String) {
        let line = "\(timestamp()) [\(getpid()) \(processName)] \(singleLine(message))\n"
        queue.async {
            let descriptor = openForAppend()
            guard descriptor >= 0 else { return }
            defer { close(descriptor) }
            let bytes = Array(line.utf8)
            _ = bytes.withUnsafeBytes { writeFully(descriptor, $0) }
        }
    }

    /// Drains queued log writes before `exit`.
    static func flush() {
        queue.sync {}
    }

    private static func timestamp() -> String {
        var now = timeval()
        gettimeofday(&now, nil)
        var seconds = now.tv_sec
        var parts = tm()
        localtime_r(&seconds, &parts)
        var buffer = [CChar](repeating: 0, count: 32)
        let length = strftime(&buffer, buffer.count, "%m-%d %H:%M:%S", &parts)
        guard length > 0 else { return "?" }
        let millis = Int(now.tv_usec) / 1000
        let padding = millis < 10 ? "00" : millis < 100 ? "0" : ""
        return String(cString: buffer) + "." + padding + String(millis)
    }

    /// Strips control bytes so untrusted peer paths cannot forge log lines.
    private static func singleLine(_ message: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in message.unicodeScalars {
            scalars.append(scalar.value < 0x20 || scalar.value == 0x7F ? "?" : scalar)
        }
        return String(scalars)
    }

    /// Opens with `O_CLOEXEC` and rotates under `flock`, checking inode to avoid clobbering a concurrent rotation.
    private static func openForAppend() -> Int32 {
        guard let (directoryPath, name) = location else { return -1 }
        let directory = ConfinedFile.openDirectory(directoryPath)
        guard directory >= 0 else { return -1 }
        defer { close(directory) }
        let flags = O_WRONLY | O_APPEND | O_CREAT
        var descriptor = ConfinedFile.open(name, in: directory, flags: flags)
        var attempts = 0
        while descriptor >= 0, attempts < 3 {
            attempts += 1
            _ = flock(descriptor, LOCK_EX)
            var held = stat()
            var named = stat()
            guard fstat(descriptor, &held) == 0, fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0 else {
                break
            }
            if held.st_ino == named.st_ino {
                guard held.st_size > rotateAtBytes else { break }
                _ = renameat(directory, name, directory, name + ".1")
            }
            close(descriptor)
            descriptor = ConfinedFile.open(name, in: directory, flags: flags)
        }
        return descriptor
    }
}
