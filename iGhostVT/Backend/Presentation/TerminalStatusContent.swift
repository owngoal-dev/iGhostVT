//
//  TerminalStatusContent.swift
//  iGhostVT
//

import Foundation

/// What covers a terminal that cannot be used as it is. The Mac's helper comes before the connection: a fresh install
/// has to offer Login Items rather than hang on “Connecting…”.
enum TerminalStatusContent: Equatable {
    struct Card: Equatable {
        let title: String
        let message: String
        let actions: [AlertAction]

        /// The same card on screen. Its buttons act on the same tab, so an equal card need not be built again.
        static func == (lhs: Card, rhs: Card) -> Bool {
            lhs.title == rhs.title && lhs.message == rhs.message
                && lhs.actions.map(\.title) == rhs.actions.map(\.title)
        }
    }

    case none
    /// The window's own question about moving to Applications sits over this.
    case dim
    /// Beside a spinner.
    case pill(String)
    case notice(String)
    /// `waiting` is the pill of a connection still being made, shown together with the transfer that waits for it.
    case transfer(ZmodemTransferInfo, waiting: String?)
    case card(Card)

    @MainActor
    init(
        store: TerminalSessionStore,
        agent: MacLaunchAgent,
        isAwaitingClose: Bool,
        onCloseTab: @escaping () -> Void,
    ) {
        self = agent.isReady ? .session(store, onCloseTab: onCloseTab) : .helper(agent)
        // The close confirmation is a card as well, and a window shows one at a time.
        if isAwaitingClose, case .card = self {
            self = .none
        }
    }

    @MainActor
    private static func helper(_ agent: MacLaunchAgent) -> TerminalStatusContent {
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

    @MainActor
    private static func session(
        _ store: TerminalSessionStore,
        onCloseTab: @escaping () -> Void,
    ) -> TerminalStatusContent {
        switch store.status {
        case .idle:
            return .pill(String(localized: "Starting…"))
        case .connecting:
            let waiting = String(localized: "Connecting…")
            return store.zmodemTransfer.map { .transfer($0, waiting: waiting) } ?? .pill(waiting)
        case let .failed(reason):
            // The shell exited normally and the tab is already closing: no card nobody can answer.
            guard store.processExitStatus == nil else { return .none }
            return .card(Card(
                title: String(localized: "Terminal Unavailable"),
                message: reason,
                actions: [
                    AlertAction("Close Tab", handler: onCloseTab),
                    AlertAction("Retry", kind: .highlighted) { store.connect() },
                ],
            ))
        case let .elsewhere(holder):
            return .card(elsewhere(store, holder: holder, onCloseTab: onCloseTab))
        case .connected:
            if let transfer = store.zmodemTransfer {
                return .transfer(transfer, waiting: nil)
            }
            if store.isAwaitingFirstOutput {
                return .pill(String(localized: "Starting Shell…"))
            }
            if store.isPasteTruncated {
                return .notice(String(localized: "Paste truncated: the program is not reading its input."))
            }
            return .none
        }
    }

    @MainActor
    private static func elsewhere(
        _ store: TerminalSessionStore,
        holder: String?,
        onCloseTab: @escaping () -> Void,
    ) -> Card {
        Card(
            title: holder.map {
                String.localizedStringWithFormat(
                    NSLocalizedString(
                        "In Use on “%@”",
                        comment: "A terminal in use on another device; %@ is that device",
                    ),
                    $0,
                )
            } ?? String(localized: "In Use in Another Window"),
            message: holder == nil
                ? String(localized: "Use Here moves it to this window.")
                : String(localized: "Use Here moves it to this device."),
            actions: [
                AlertAction("Close Tab", handler: onCloseTab),
                AlertAction("Use Here", kind: .highlighted) { store.takeOver() },
            ],
        )
    }
}
