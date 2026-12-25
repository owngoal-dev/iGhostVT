import Darwin
import Foundation
import Network

/// A device this one has paired with: what to call it, and the key that
/// opens a link to it. The key is the whole of the pairing — whoever holds
/// it is this device to that host.
struct PairedRemoteHost: Codable, Equatable, Identifiable, Sendable {
    /// The host's own id, from its Bonjour TXT record and the pairing reply.
    var id: String
    /// What the host calls itself — its device name, kept in step with its
    /// advertisement (`PairedRemoteHostStore.syncName`).
    var name: String
    /// What the user calls it here, when they named it; nil follows `name`.
    var nickname: String? = nil
    /// This device's id as that host knows it.
    var deviceID: String
    var deviceKey: Data
    var pairedAt: Date
    /// The address it was last reached at directly, as the connection
    /// resolved it — never the relay's. The way back in on a launch where
    /// the browser has not seen the host yet.
    var lastAddress: String?
    /// When a link last reached it — pairing, then every connection.
    var lastSeen: Date? = nil

    /// The name to show: the nickname, or the device's own.
    var displayName: String {
        nickname ?? name
    }

    /// Where to try when the browser has not found the host: the address
    /// it last answered at.
    var lastEndpoint: NWEndpoint? {
        guard let lastAddress, let port = NWEndpoint.Port(rawValue: RemoteAccess.port) else { return nil }
        return .hostPort(host: NWEndpoint.Host(lastAddress), port: port)
    }
}

/// Shared paired-host store (`RemoteHosts.json`) accessed by the app and `ighostvt-cli`.
/// Mutations run under directory `flock` with atomic 0600 temp-file rename; `Stamp` tracks inode changes.
enum PairedHostFile {
    static let fileName = "RemoteHosts.json"

    /// Which file was read: a rename makes a new inode, so two equal
    /// stamps are the same write.
    struct Stamp: Equatable, Sendable {
        var device: dev_t
        var inode: ino_t
        var size: off_t
        var modified: timespec

        static func == (lhs: Stamp, rhs: Stamp) -> Bool {
            lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.size == rhs.size
                && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
        }

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec
        }
    }

    /// A few dozen hosts are a few KiB; anything far past that is not ours.
    private static let maximumFileByteCount = 1 << 20

    /// The file's stamp now; nil when there is none.
    static func stamp(at url: URL) -> Stamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Stamp(info)
    }

    /// What the file at the name said. Only `none` and `hosts` say who is
    /// paired: the other two are a file whose pairings are not known.
    enum Reading: Equatable, Sendable {
        /// No file of ours.
        case none
        case hosts([PairedRemoteHost], Stamp)
        /// Read, and not a list of hosts.
        case damaged(Stamp)
        /// There, and not to be read now: iOS keeps it closed from a restart
        /// until the first unlock, and may open the app before that.
        case unreadable

        /// Nil when the file does not tell.
        var hosts: [PairedRemoteHost]? {
            switch self {
            case .none: []
            case let .hosts(hosts, _): hosts
            case .damaged, .unreadable: nil
            }
        }

        var stamp: Stamp? {
            switch self {
            case let .hosts(_, stamp), let .damaged(stamp): stamp
            case .none, .unreadable: nil
            }
        }
    }

    /// The hosts in the file and the stamp of the file they came from, where
    /// a file that does not tell is no hosts too.
    static func read(at url: URL) -> (hosts: [PairedRemoteHost], stamp: Stamp?) {
        let reading = reading(at: url)
        return (reading.hosts ?? [], reading.stamp)
    }

    /// Never follows a symlink at the name.
    static func reading(at url: URL) -> Reading {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            return errno == ENOENT || errno == ELOOP ? .none : .unreadable
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return .unreadable }
        guard info.st_mode & S_IFMT == S_IFREG else { return .none }
        guard info.st_size <= maximumFileByteCount else { return .damaged(Stamp(info)) }
        guard let data = try? file.readToEnd() ?? Data() else { return .unreadable }
        guard var hosts = try? JSONDecoder().decode([PairedRemoteHost].self, from: data) else {
            return .damaged(Stamp(info))
        }
        // Only IPv4 addresses are cached for direct reconnect; strip non-IPv4 values.
        for index in hosts.indices {
            if let address = hosts[index].lastAddress, IPv4Address(address) == nil {
                hosts[index].lastAddress = nil
            }
        }
        return .hosts(hosts, Stamp(info))
    }

    /// Runs `body` holding the directory's lock, which every writer of the
    /// file takes; the directory is made (0700) if it is missing. Nil when
    /// the directory cannot be made or locked.
    static func withLock<T>(at url: URL, _ body: () -> T) -> T? {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700],
        )
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { return nil }
        }
        defer { flock(descriptor, LOCK_UN) }
        return body()
    }

    /// Where a damaged file goes when a new one takes its name.
    static func damagedURL(for url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("damaged.json")
    }

    /// Replaces the file with `hosts`, sorted by name; the stamp of the
    /// new file, nil when it could not be written. A file that cannot be
    /// read is not replaced: its pairings would be lost. Call inside
    /// `withLock`.
    @discardableResult
    static func write(_ hosts: [PairedRemoteHost], at url: URL) -> Stamp? {
        switch reading(at: url) {
        case .none, .hosts:
            break
        case .damaged:
            guard rename(url.path, damagedURL(for: url).path) == 0 else { return nil }
        case .unreadable:
            return nil
        }
        let sorted = hosts.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard let data = try? JSONEncoder().encode(sorted) else { return nil }
        return replace(url, with: data, synced: true)
    }

    /// Replaces the file at `url` with a temporary one beside it, renamed
    /// over the name and, when `synced`, flushed to disk first; the stamp of
    /// the new file, nil when it could not be written. Call inside `withLock`.
    static func replace(_ url: URL, with data: Data, synced: Bool) -> Stamp? {
        let directory = url.deletingLastPathComponent().path
        let stem = url.deletingPathExtension().lastPathComponent
        var template = Array("\(directory)/.\(stem).XXXXXX".utf8CString)
        // 0600 from the first byte: the keys are never readable by anyone
        // else, not even for a moment.
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { return nil }
        let temporary = String(cString: template)
        #if os(iOS) && !targetEnvironment(macCatalyst)
            // Class C, as the app always wrote it: a tab that reconnects in
            // the background after a reboot-and-unlock still reads it.
            _ = fcntl(descriptor, F_SETPROTECTIONCLASS, 3)
        #endif
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let written = (try? file.write(contentsOf: data)) != nil && (!synced || fsync(descriptor) == 0)
        var info = stat()
        let stated = fstat(descriptor, &info) == 0
        // Closed only here: a handle released after its last use would
        // close `descriptor` under the calls above.
        try? file.close()
        // `rename` replaces a symlink left at the name rather than
        // following it.
        guard written, stated, rename(temporary, url.path) == 0 else {
            unlink(temporary)
            return nil
        }
        return Stamp(info)
    }
}

/// In-memory cache of `RemoteHosts.json` synced across processes via directory `flock` and a vnode watcher.
/// Ignores self-writes by `Stamp` and fires `onExternalChange` only when decoded hosts actually differ,
/// or could not be read before.
final class PairedHostCache: @unchecked Sendable {
    let url: URL
    private let onExternalChange: @Sendable () -> Void
    private let lock = NSLock()
    private let watchQueue = DispatchQueue(label: "\(AppEdition.identifierPrefix).paired-hosts.watch")
    /// What the file last said, or what this process last wrote. Nil until
    /// it can be read: a failure is tried again, never kept as the answer.
    private var held: PairedHostFile.Reading?
    private var hasFailedToRead = false
    private var watcher: DispatchSourceFileSystemObject?

    init(url: URL, onExternalChange: @escaping @Sendable () -> Void) {
        self.url = url
        self.onExternalChange = onExternalChange
    }

    deinit {
        watcher?.cancel()
    }

    var hosts: [PairedRemoteHost] {
        knownHosts ?? []
    }

    /// Nil while there is a file that does not tell who is paired, which is
    /// not the same as nobody.
    var knownHosts: [PairedRemoteHost]? {
        let (hosts, isLate) = lock.withLock { () -> ([PairedRemoteHost]?, Bool) in
            let isLate = loadLocked()
            return (held?.hosts, isLate)
        }
        if isLate {
            onExternalChange()
        }
        return hosts
    }

    /// One change. `change` says whether it changed anything; nothing is
    /// written when it did not. True when the file now holds the change;
    /// `failed` hears of a change that could not be written.
    @discardableResult
    func modify(failed: () -> Void = {}, _ change: (inout [PairedRemoteHost]) -> Bool) -> Bool {
        let (isWritten, isLate) = lock.withLock { () -> (Bool, Bool) in
            let isLate = loadLocked()
            let written = PairedHostFile.withLock(at: url) { () -> Bool in
                // Another process wrote since this one last looked: start
                // from what it wrote, not from the cache.
                if held == nil || PairedHostFile.stamp(at: url) != held?.stamp {
                    guard readLocked() else {
                        failed()
                        return false
                    }
                }
                var hosts = held?.hosts ?? []
                guard change(&hosts) else { return false }
                guard PairedHostFile.write(hosts, at: url) != nil else {
                    failed()
                    return false
                }
                // What was written, in the order it was written.
                readLocked()
                return true
            }
            return (written ?? false, isLate)
        }
        if isLate {
            onExternalChange()
        }
        return isWritten
    }

    /// Looks at the file again: for when it may have become readable, which
    /// changes nothing the watcher sees.
    func recheck() {
        let isChanged = lock.withLock { () -> Bool in
            guard let before = held else { return loadLocked() }
            guard PairedHostFile.stamp(at: url) != before.stamp, readLocked() else { return false }
            return held?.hosts != before.hosts
        }
        if isChanged {
            onExternalChange()
        }
    }

    /// Reads the file unless it has been. True when an earlier try failed:
    /// whoever asked then was told of no hosts.
    private func loadLocked() -> Bool {
        guard held == nil else { return false }
        watchLocked()
        guard readLocked() else {
            hasFailedToRead = true
            return false
        }
        return hasFailedToRead
    }

    /// False when the file cannot be read now: what is held stands.
    @discardableResult
    private func readLocked() -> Bool {
        let reading = PairedHostFile.reading(at: url)
        guard reading != .unreadable else { return false }
        if case let .damaged(stamp) = reading, case let .hosts(hosts, _) = held {
            // Damaged since it was read, it says nothing against the hosts held here. They stand in for it, under its
            // stamp: the next change starts from them and writes them all back.
            held = .hosts(hosts, stamp)
        } else {
            held = reading
        }
        return true
    }

    private func watchLocked() {
        guard watcher == nil else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700],
        )
        let descriptor = open(directory.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete],
            queue: watchQueue,
        )
        // Something in the directory moved: another process's file is read,
        // and announced only when its hosts are not the ones held.
        source.setEventHandler { [weak self] in self?.recheck() }
        source.setCancelHandler { close(descriptor) }
        watcher = source
        source.resume()
    }
}
