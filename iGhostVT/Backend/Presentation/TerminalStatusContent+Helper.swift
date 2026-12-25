//
//  TerminalStatusContent+Helper.swift
//  iGhostVT
//

import Foundation

/// What covers a terminal while the Mac's helper cannot run it. Ghost Remote has no helper.
extension TerminalStatusContent {
    @MainActor
    static func helper(_ agent: MacLaunchAgent) -> TerminalStatusContent {
        switch agent.status {
        case .notApplicable, .unsupported, .enabled:
            .none
        case .needsRelocation:
            .dim
        case .rebinding:
            .pill(String(localized: "Updating Terminal Helper…"))
        case .notRegistered:
            .card(Card(
                title: String(localized: "Turn On Terminal Helper"),
                message: String(
                    localized: """
                    The background helper that runs your terminals is switched \
                    off. Turn it back on to open a terminal.
                    """,
                ),
                actions: [AlertAction("Turn On Helper", kind: .highlighted) { agent.activate() }],
            ))
        case .needsApproval:
            .card(Card(
                title: String(localized: "Allow Terminal Helper"),
                message: String(
                    localized: """
                    iGhostVT needs its background helper before it can open a \
                    terminal. Turn on iGhostVT under Login Items in System \
                    Settings.
                    """,
                ),
                actions: [
                    AlertAction("Check Again") { agent.refresh() },
                    AlertAction("Open Login Items", kind: .highlighted) { agent.openLoginItemsSettings() },
                ],
            ))
        case .brokenInstallation:
            .card(Card(
                title: String(localized: "Broken Installation"),
                message: String(
                    localized: """
                    Part of iGhostVT is missing, so it cannot open a terminal. \
                    Download iGhostVT again and replace this copy.
                    """,
                ),
                actions: [
                    AlertAction("Quit") { agent.quit() },
                    AlertAction("Download", kind: .highlighted) { openInSystem(MacLaunchAgent.downloadPageURL) },
                ],
            ))
        case let .failed(reason):
            .card(Card(
                title: String(localized: "Terminal Helper Unavailable"),
                message: reason,
                actions: [
                    AlertAction("Check Again") { agent.refresh() },
                    AlertAction("Turn On Helper", kind: .highlighted) { agent.activate() },
                ],
            ))
        }
    }
}
