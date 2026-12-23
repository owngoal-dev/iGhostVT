import Foundation

/// In-memory byte offset (`iGhostVTWireKey.outputOffset`) held by a tab's terminal across reconnects,
/// allowing reattach to fetch only missed output instead of a full replay. Also whether an attach
/// of the tab's is still unanswered, which outlives the transport that sent it.
final class SessionOutputPosition: @unchecked Sendable {
    private let lock = NSLock()
    private var sessionID: UInt64?
    private var offset: UInt64 = 0
    private var unansweredAttachSentAt: DispatchTime?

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

    /// Returns when the attach before this one was sent, if the host never answered it.
    func noteAttachSent() -> DispatchTime? {
        lock.withLock {
            defer { unansweredAttachSentAt = .now() }
            return unansweredAttachSentAt
        }
    }

    func noteAttachAnswered() {
        lock.withLock { unansweredAttachSentAt = nil }
    }
}
