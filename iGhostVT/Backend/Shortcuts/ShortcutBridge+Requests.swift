//
//  ShortcutBridge+Requests.swift
//  iGhostVT
//

import Foundation
import notify

/// Requests from outside the app: `ighostvt-cli app attach` and `ighostvt://` URLs. Ghost Remote takes neither.
extension ShortcutBridge {
    // MARK: - The command line

    private static var requestedSessionID: UInt64?
    private static var isHoldingShowRequests = false

    /// Handles `ighostvt-cli app attach` notifications (unauthenticated, so validated against `listSessions` and rate-limited to 4 Hz).
    static func observeShowRequests() {
        var token: Int32 = 0
        notify_register_dispatch(iGhostVTProtocol.showSessionNotification, &token, .main) { token in
            var sessionID: UInt64 = 0
            guard notify_get_state(token, &sessionID) == NOTIFY_STATUS_OK, sessionID > 0 else { return }
            MainActor.assumeIsolated {
                requestedSessionID = sessionID
                showRequestedSession()
            }
        }
    }

    private static func showRequestedSession() {
        guard !isHoldingShowRequests, let sessionID = requestedSessionID else { return }
        isHoldingShowRequests = true
        requestedSessionID = nil
        XPCDaemonTransport.listSessions { rows in
            guard rows?.contains(where: { $0.id == sessionID }) == true else { return }
            Task { @MainActor in
                _ = try? await showSession(sessionID, closesIfSessionIsGone: true)
            }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            isHoldingShowRequests = false
            showRequestedSession()
        }
    }

    // MARK: - URLs

    /// Navigation only (`ighostvt://session/<id>`, `ighostvt://new`, or a folder URL); never executes commands.
    static func handle(_ url: URL) {
        guard let link = TerminalLink(url) else {
            LaunchRequest.settle()
            return
        }
        Task { @MainActor in
            defer { LaunchRequest.settle() }
            switch link {
            case let .session(id):
                _ = try? await showSession(id)
            case let .new(directory):
                if let directory {
                    guard let manager = try? await frontTabManager() else { return }
                    _ = manager.newTab(.directory(TerminalDirectory(path: directory)))
                } else {
                    _ = try? await openNewTab()
                }
            }
        }
    }
}
