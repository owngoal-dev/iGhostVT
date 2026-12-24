//
//  DaemonSessionDirectory.swift
//  iGhostVT
//

import Foundation

/// Cached view of the local daemon's session registry (`listSessions`), never persisted.
@MainActor
final class DaemonSessionDirectory {
    static let shared = DaemonSessionDirectory()

    private(set) var sessions: [XPCDaemonTransport.SessionSummary] = []
    private var hasClaimedResumable = false
    /// Filters dying sessions out of in-flight `listSessions` replies until the daemon drops them.
    private var pendingKills: Set<UInt64> = []

    private init() {}

    /// Claims unattached or remotely held sessions once per launch window; stays open if the daemon did not reply.
    func claimResumable(
        completion: @escaping @MainActor @Sendable (
            _ rows: [XPCDaemonTransport.SessionSummary],
            _ answered: Bool
        ) -> Void,
    ) {
        guard !hasClaimedResumable else {
            completion([], false)
            return
        }
        hasClaimedResumable = true
        XPCDaemonTransport.listSessions { rows in
            Task { @MainActor in
                let answered = rows != nil
                if !answered {
                    self.hasClaimedResumable = false
                }
                let rows = rows ?? []
                self.sessions = rows
                completion(rows.filter { !$0.isAttached || $0.holder != nil }, answered)
            }
        }
    }

    func releaseResumableClaim() {
        hasClaimedResumable = false
    }

    /// Evicts immediately on close so Live Activity updates don't wait on an XPC round-trip.
    func evict(_ id: UInt64) {
        pendingKills.insert(id)
        sessions.removeAll { $0.id == id }
    }

    func refresh() {
        XPCDaemonTransport.listSessions { rows in
            Task { @MainActor in
                var rows = rows ?? []
                self.pendingKills.formIntersection(rows.map(\.id))
                rows.removeAll { self.pendingKills.contains($0.id) }
                guard rows != self.sessions else { return }
                self.sessions = rows
                SessionActivityController.shared.refresh()
            }
        }
    }
}
