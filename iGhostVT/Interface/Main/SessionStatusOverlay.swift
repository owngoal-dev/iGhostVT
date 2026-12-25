//
//  SessionStatusOverlay.swift
//  iGhostVT
//

import SwiftUI
import UIKit

/// Inline overlay for non-usable session states (startup pills, error/takeover cards, Zmodem progress).
/// Consults `MacLaunchAgent` before `store.status` so fresh Mac installs prompt Login Items instead of hanging on "Connecting…".
struct SessionStatusOverlay: View {
    @ObservedObject var store: TerminalSessionStore
    @ObservedObject private var agent = MacLaunchAgent.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Background tabs keep their overlay mounted; only the active one may claim first responder.
    var isActive: Bool
    /// Hides the inline alert card while the close confirmation modal is up so alerts never stack.
    var isAwaitingClose = false
    var onCloseTab: () -> Void

    var body: some View {
        content
            .animation(DS.Motion.smooth, value: store.status)
            .animation(DS.Motion.smooth, value: store.isAwaitingFirstOutput)
            .animation(DS.Motion.smooth, value: store.isPasteTruncated)
            .animation(DS.Motion.smooth, value: store.zmodemTransfer)
            .animation(DS.Motion.smooth, value: agent.status)
            .animation(DS.Motion.smooth, value: isAwaitingClose)
    }

    @ViewBuilder
    private var content: some View {
        if agent.isReady {
            sessionContent
        } else if agent.status == .rebinding {
            pill("Updating Terminal Helper…")
        } else {
            dimmedCard { agentCard }
        }
    }

    @ViewBuilder
    private var agentCard: some View {
        switch agent.status {
        case .needsRelocation:
            // Window's `relocationPrompt` modal sits over this dim.
            EmptyView()
        case .notRegistered:
            StatusCardView(
                title: String(localized: "Turn On Terminal Helper"),
                message: String(
                    localized: """
                    The background helper that runs your terminals is switched \
                    off. Turn it back on to open a terminal.
                    """,
                ),
                actions: [AlertAction("Turn On Helper", isDefault: true) { agent.activate() }],
                claimsFirstResponder: isActive,
            )
        case .needsApproval:
            StatusCardView(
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
                    AlertAction("Open Login Items", isDefault: true) {
                        agent.openLoginItemsSettings()
                    },
                ],
                claimsFirstResponder: isActive,
            )
        case .brokenInstallation:
            StatusCardView(
                title: String(localized: "Broken Installation"),
                message: String(
                    localized: """
                    Part of iGhostVT is missing, so it cannot open a terminal. \
                    Download iGhostVT again and replace this copy.
                    """,
                ),
                actions: [
                    AlertAction("Quit") { agent.quit() },
                    AlertAction("Download", isDefault: true) {
                        UIApplication.shared.open(MacLaunchAgent.downloadPageURL)
                    },
                ],
                claimsFirstResponder: isActive,
            )
        case let .failed(reason):
            StatusCardView(
                title: String(localized: "Terminal Helper Unavailable"),
                message: reason,
                actions: [
                    AlertAction("Check Again") { agent.refresh() },
                    AlertAction("Turn On Helper", isDefault: true) { agent.activate() },
                ],
                claimsFirstResponder: isActive,
            )
        case .notApplicable, .unsupported, .rebinding, .enabled:
            EmptyView()
        }
    }

    @ViewBuilder
    private var sessionContent: some View {
        switch store.status {
        case .idle:
            pill("Starting…")

        case .connecting:
            ZStack {
                pill("Connecting…")
                if let transfer = store.zmodemTransfer {
                    transferPill(transfer)
                }
            }

        case let .failed(reason):
            // Suppress disconnect card when the shell exited normally and the tab is already closing.
            if store.processExitStatus == nil, !isAwaitingClose {
                dimmedCard { alertCard(reason: reason) }
            }

        case let .elsewhere(holder):
            if !isAwaitingClose {
                dimmedCard { elsewhereCard(holder: holder) }
            }

        case .connected:
            if let transfer = store.zmodemTransfer {
                transferPill(transfer)
            } else if store.isAwaitingFirstOutput {
                pill("Starting Shell…")
            } else if store.isPasteTruncated {
                notice("Paste truncated: the program is not reading its input.")
            }
        }
    }

    private func dimmedCard(@ViewBuilder _ content: () -> some View) -> some View {
        ZStack {
            Color.black.opacity(0.25)
                .ignoresSafeArea()
            content()
                .padding(DS.Padding.l)
        }
        // Extend under the glass bars so the dim doesn't stop at their edge.
        .ignoresSafeArea(.container)
        .transition(.opacity)
    }

    private func transferPill(_ transfer: ZmodemTransferInfo) -> some View {
        let isCompact = !horizontalSizeClass.usesRegularChrome
        return ZmodemTransferPill(info: transfer) { store.cancelZmodemTransfer() }
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: isCompact ? .bottom : .bottomTrailing,
            )
            .padding(DS.Padding.l)
            .transition(isCompact ? .scale(scale: 0.85).combined(with: .opacity) : .opacity)
    }

    private func pill(_ title: LocalizedStringKey) -> some View {
        HStack(spacing: DS.Padding.s) {
            ProgressView()
                .accessibilityHidden(true)
            Text(title)
                .font(DS.Font.labelEmphasis)
        }
        .padding(.horizontal, DS.Padding.l)
        .padding(.vertical, DS.Padding.m)
        .barGlass(in: Capsule(), interactive: false)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .transition(.opacity)
    }

    private func notice(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(DS.Font.labelEmphasis)
            .multilineTextAlignment(.center)
            .padding(.horizontal, DS.Padding.l)
            .padding(.vertical, DS.Padding.m)
            .barGlass(in: Capsule(), interactive: false)
            .padding(.horizontal, DS.Padding.l)
            .transition(.opacity)
    }

    private func elsewhereCard(holder: String?) -> some View {
        StatusCardView(
            title: holder.map {
                String.localizedStringWithFormat(
                    NSLocalizedString(
                        "In Use on “%@”",
                        comment: "A terminal in use on another device; %@ is that device"
                    ),
                    $0,
                )
            } ?? String(localized: "In Use in Another Window"),
            message: holder == nil
                ? String(localized: "Use Here moves it to this window.")
                : String(localized: "Use Here moves it to this device."),
            actions: [
                AlertAction("Close Tab") {
                    onCloseTab()
                },
                AlertAction("Use Here", isDefault: true) {
                    store.takeOver()
                },
            ],
            claimsFirstResponder: isActive,
        )
    }

    private func alertCard(reason: String) -> some View {
        StatusCardView(
            title: String(localized: "Terminal Unavailable"),
            message: reason,
            actions: [
                AlertAction("Close Tab") {
                    onCloseTab()
                },
                AlertAction("Retry", isDefault: true) {
                    store.connect()
                },
            ],
            claimsFirstResponder: isActive,
        )
    }
}
