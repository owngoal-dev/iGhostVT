//
//  TabManager+Text.swift
//  iGhostVT
//

import Foundation

extension TabManager {
    var tabCountText: String {
        String.localizedStringWithFormat(
            NSLocalizedString("%lld Tabs", comment: "Count of open tabs, as a heading"),
            tabs.count,
        )
    }

    func hasOpenRemoteSession(_ session: XPCDaemonTransport.SessionSummary, on host: PairedRemoteHost) -> Bool {
        tabs.contains { $0.remoteHostID == host.id && $0.remoteSessionID == session.id }
    }
}
