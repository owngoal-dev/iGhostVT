import CryptoKit
import Darwin
import Foundation
import Network

/// Where a paired host's direct address has stopped answering, per network
/// the device is on (`RemotePaths.json`, 0600, beside `RemoteHosts.json`),
/// shared by the app and `ighostvt-cli` and kept across launches. There a
/// connection dials the relay and direct at once, instead of giving direct
/// a head start it would lose (`RemoteDaemonLink.plan`), so a direct
/// address that answers again still wins, and clears the mark. Losing a
/// race it had no head start in renews nothing: a direct address that
/// answers, only more slowly than the relay, leads again within `lifetime`.
///
/// Names neither host nor network: a mark is an HMAC, under the key the
/// device was paired with, of the host's id and the network's signature.
/// A mark is a hint — a file that cannot be read or written is no marks.
enum RemotePathFile {
    static let fileName = "RemotePaths.json"
    /// A mark not renewed for this long is forgotten: where direct never
    /// answers, one connection a day waits out its head start again.
    static let lifetime: TimeInterval = 24 * 60 * 60
    /// Marks kept; the oldest go first.
    static let capacity = 64
    /// While direct keeps losing, a mark is rewritten at most this often.
    static let renewalInterval: TimeInterval = 60 * 60

    /// Far past `capacity` marks: not ours.
    private static let maximumFileByteCount = 64 * 1024

    private struct Mark: Codable, Equatable {
        var key: String
        var at: Date
    }

    /// The network a path runs over: the type of the interface it prefers
    /// and its gateways. Nil when it is not satisfied. No SSID, nothing
    /// that needs a permission.
    static func network(of path: NWPath) -> String? {
        guard path.status == .satisfied else { return nil }
        let kind = switch path.availableInterfaces.first?.type ?? .other {
        case .wifi: "wifi"
        case .wiredEthernet: "wired"
        case .cellular: "cellular"
        case .loopback: "loopback"
        case .other: "other"
        @unknown default: "other"
        }
        let gateways = Set(path.gateways.compactMap { gateway -> String? in
            guard case let .hostPort(host, _) = gateway else { return nil }
            return RemoteNetwork.hostDescription(host)
        })
        return ([kind] + gateways.sorted()).joined(separator: " ")
    }

    /// The network the device is on now, from a path monitor's first
    /// report (well under a millisecond); nil when none came within
    /// `timeout` or there is no network. For a process that does not keep
    /// a monitor running.
    static func currentNetwork(within timeout: TimeInterval) -> String? {
        let monitor = NWPathMonitor()
        let first = FirstReport()
        monitor.pathUpdateHandler = { path in
            first.set(network(of: path))
        }
        monitor.start(queue: DispatchQueue(label: "wiki.qaq.ighostvt.remote-paths.network"))
        defer { monitor.cancel() }
        return first.wait(timeout)
    }

    /// Direct has failed from `network`, or lost the race to the relay
    /// there despite its head start.
    static func relayLeads(to host: PairedRemoteHost, on network: String?, at url: URL, now: Date = Date()) -> Bool {
        guard let network else { return false }
        let key = key(for: host, on: network)
        return read(at: url).contains { $0.key == key && isLive($0, now: now) }
    }

    /// Direct failed, or lost the race to the relay despite its head
    /// start: marked, or the mark renewed once it is `renewalInterval` old.
    static func noteDirectFailed(to host: PairedRemoteHost, on network: String?, at url: URL, now: Date = Date()) {
        guard let network else { return }
        let key = key(for: host, on: network)
        let isFresh = { (marks: [Mark]) in
            marks.contains { $0.key == key && (0 ..< renewalInterval).contains(now.timeIntervalSince($0.at)) }
        }
        guard !isFresh(read(at: url)) else { return }
        modify(at: url, now: now) { marks in
            guard !isFresh(marks) else { return false }
            marks.removeAll { $0.key == key }
            marks.append(Mark(key: key, at: now))
            return true
        }
    }

    /// Direct answered: the mark, if any, is cleared. Reads, and writes
    /// only when there was one.
    static func noteDirectAnswered(to host: PairedRemoteHost, on network: String?, at url: URL) {
        guard let network else { return }
        let key = key(for: host, on: network)
        guard read(at: url).contains(where: { $0.key == key }) else { return }
        modify(at: url, now: Date()) { marks in
            let count = marks.count
            marks.removeAll { $0.key == key }
            return marks.count != count
        }
    }

    /// Not expired, and not from a clock that has since gone back.
    private static func isLive(_ mark: Mark, now: Date) -> Bool {
        (0 ..< lifetime).contains(now.timeIntervalSince(mark.at))
    }

    private static func key(for host: PairedRemoteHost, on network: String) -> String {
        let message = Data("ighostvt relay-first v1\u{0}\(host.id)\u{0}\(network)".utf8)
        let code = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: host.deviceKey))
        return Data(code).prefix(16).base64EncodedString()
    }

    /// Never follows a symlink at the name; anything unreadable is no marks.
    private static func read(at url: URL) -> [Mark] {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return [] }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= maximumFileByteCount,
              let data = try? file.readToEnd()
        else { return [] }
        return (try? JSONDecoder().decode([Mark].self, from: data)) ?? []
    }

    /// One change under the lock every writer of the directory takes
    /// (`PairedHostFile.withLock`), from what the file holds then; expired
    /// marks are dropped and at most `capacity` kept, the newest.
    private static func modify(at url: URL, now: Date, _ change: (inout [Mark]) -> Bool) {
        _ = PairedHostFile.withLock(at: url) {
            var marks = read(at: url).filter { isLive($0, now: now) }
            guard change(&marks) else { return }
            marks.sort { $0.at > $1.at }
            marks = Array(marks.prefix(capacity))
            guard let data = try? JSONEncoder().encode(marks) else { return }
            write(data, at: url)
        }
    }

    /// A 0600 temporary file renamed over the name, never written through
    /// a symlink left there. Not synced: a mark a crash loses costs one
    /// head start. Call inside `PairedHostFile.withLock`.
    private static func write(_ data: Data, at url: URL) {
        var template = Array((url.deletingLastPathComponent().path + "/.RemotePaths.XXXXXX").utf8CString)
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { return }
        let temporary = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        #if os(iOS) && !targetEnvironment(macCatalyst)
            // Class C, as the paired hosts: a tab that reconnects in the
            // background after a reboot-and-unlock still reads it.
            _ = fcntl(descriptor, F_SETPROTECTIONCLASS, 3)
        #endif
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let isWritten = (try? file.write(contentsOf: data)) != nil
        try? file.close()
        guard isWritten, rename(temporary, url.path) == 0 else {
            unlink(temporary)
            return
        }
    }
}

/// The first network a monitor reports, handed across its queue.
private final class FirstReport: @unchecked Sendable {
    private let lock = NSLock()
    private let reported = DispatchSemaphore(value: 0)
    private var network: String?
    private var isSet = false

    func set(_ network: String?) {
        let isFirst = lock.withLock {
            guard !isSet else { return false }
            isSet = true
            self.network = network
            return true
        }
        if isFirst {
            reported.signal()
        }
    }

    func wait(_ timeout: TimeInterval) -> String? {
        guard reported.wait(timeout: .now() + timeout) == .success else { return nil }
        return lock.withLock { network }
    }
}
