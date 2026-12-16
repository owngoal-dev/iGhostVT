import Darwin

/// Monotonically reserves session-id blocks on disk under `flock` so restarted `ighostvtd-io` processes
/// never reuse an id a reconnecting client might still hold.
struct SessionIDReservation {
    static let blockSize: UInt64 = 64
    static let pathOverrideVariable = "IGHOSTVT_SESSION_ID_STORE"

    static var defaultPath: String {
        if let override = getenv(pathOverrideVariable), override.pointee != 0 {
            return String(cString: override)
        }
        let log = iGhostVTProtocol.daemonLogPath
        let directory = log[..<(log.lastIndex(of: "/") ?? log.startIndex)]
        return directory + "/ighostvtd.session-ids"
    }

    private let path: String
    private var next: UInt64
    private var reservedEnd: UInt64

    init(path: String = Self.defaultPath) {
        self.path = path
        let start = max(Self.update(path: path, atLeast: 0) ?? 1, 1)
        next = start
        reservedEnd = start
    }

    mutating func skip(past id: UInt64) {
        next = max(next, id &+ 1)
    }

    mutating func take() -> UInt64 {
        if next >= reservedEnd {
            let wanted = next &+ Self.blockSize
            reservedEnd = Self.update(path: path, atLeast: wanted).map { max($0, wanted) } ?? wanted
        }
        let id = next
        next &+= 1
        return id
    }

    private static func update(path: String, atLeast value: UInt64) -> UInt64? {
        let descriptor = ConfinedFile.open(path, flags: O_RDWR | O_CREAT)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { return nil }
        defer { flock(descriptor, LOCK_UN) }

        var buffer = [UInt8](repeating: 0, count: 32)
        let count = pread(descriptor, &buffer, buffer.count - 1, 0)
        let digits = count > 0 ? buffer[..<count].prefix { (48 ... 57).contains($0) } : []
        let stored = UInt64(String(decoding: digits, as: UTF8.self))
        let result = max(stored ?? 0, value)
        guard result != stored else { return result }
        let text = Array("\(result)\n".utf8)
        let written = text.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, 0) }
        guard written == text.count else { return stored }
        ftruncate(descriptor, off_t(text.count))
        return result
    }
}
