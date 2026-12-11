import Foundation

/// In-memory byte offset (`iGhostVTWireKey.outputOffset`) held by a tab's terminal across reconnects,
/// allowing reattach to fetch only missed output instead of a full replay.
final class SessionOutputPosition: @unchecked Sendable {
    private let lock = NSLock()
    private var sessionID: UInt64?
    private var offset: UInt64 = 0

    func offset(in sessionID: UInt64?) -> UInt64? {
        lock.withLock {
            guard let sessionID, self.sessionID == sessionID else { return nil }
            return offset
        }
    }

    /// Updates the position from the host; `nil` clears tracking (e.g. hosts without offset support).
    func set(sessionID: UInt64, offset: UInt64?) {
        lock.withLock {
            guard let offset else {
                self.sessionID = nil
                return
            }
            self.sessionID = sessionID
            self.offset = offset
        }
    }

    func advance(sessionID: UInt64, by count: Int) {
        lock.withLock {
            guard self.sessionID == sessionID else { return }
            offset &+= UInt64(count)
        }
    }
}
