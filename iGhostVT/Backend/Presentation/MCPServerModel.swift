//
//  MCPServerModel.swift
//  iGhostVT
//

import Combine
import Foundation

/// Controls the MCP server and holds the daemon's consent window open only while this page is visible.
/// Unrenewed windows lapse after a few minutes, and closing the page closes the window and refuses pending requests.
@MainActor
final class MCPServerModel: ObservableObject {
    /// Under the switch on both platforms.
    static var note: String {
        String(localized: """
        Lets AI apps on this device and on your local network use your terminals, here and on paired devices. \
        Keep this page open while you connect a new app, so you can approve it.
        """)
    }

    @Published private(set) var status = MCPServerStatus()
    /// Read again with the status: the address on the network can change
    /// while the page is up.
    @Published private(set) var addresses = MCPServerAddress.all

    private var loop: Task<Void, Never>?
    private weak var window: PlatformWindow?
    private var shown: (requestID: UInt64, alert: SystemAlert)?
    private var answered: Set<UInt64> = []

    func setWindow(_ window: PlatformWindow?) {
        self.window = window
    }

    func pageAppeared() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var renewedAt = Date.distantPast
            var askedStatusAt = Date.distantPast
            while !Task.isCancelled {
                guard let model = self else { return }
                if Date().timeIntervalSince(askedStatusAt) >= 3 {
                    model.status = await MCPServerControl.status()
                    model.refreshAddress()
                    askedStatusAt = Date()
                }
                if model.status.isEnabled {
                    if Date().timeIntervalSince(renewedAt) >= 30, await MCPServerControl.setConsentWindow(open: true) {
                        renewedAt = Date()
                    }
                    model.show(await MCPServerControl.waitingRequests())
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func pageDisappeared() {
        loop?.cancel()
        loop = nil
        let stale = shown
        shown = nil
        stale?.alert.close()
        Task { await MCPServerControl.setConsentWindow(open: false) }
    }

    func setEnabled(_ enabled: Bool) {
        status.isEnabled = enabled
        Task {
            status = await MCPServerControl.setEnabled(enabled)
        }
    }

    /// The button goes at once; the restarted server reports none.
    func forgetClients() {
        status.authorizedClients = 0
        Task {
            status = await MCPServerControl.forgetClients()
        }
    }

    func copy(_ address: String) {
        copyToPasteboard(address)
        CopiedIndicator.present(in: window)
    }

    private func refreshAddress() {
        let current = MCPServerAddress.all
        if current != addresses {
            addresses = current
        }
    }

    /// One alert at a time, for the oldest request not answered yet; an
    /// alert whose request ran out or was settled meanwhile goes away.
    private func show(_ waiting: [MCPConsentRequest]) {
        if let shown {
            guard !waiting.contains(where: { $0.id == shown.requestID }) else { return }
            self.shown = nil
            shown.alert.close()
        }
        guard let request = waiting.first(where: { !answered.contains($0.id) }), let window else { return }
        let name = request.clientName.isEmpty ? String(localized: "An MCP client") : request.clientName
        let alert = SystemAlert(
            title: "“\(name)” Would Like to Use Your Terminals",
            message: "It could run commands, and read and type in every terminal, here and on paired devices. Allow it only if \(name) shows the code \(request.spacedCode).",
            isUnasked: true,
            actions: [
                AlertAction("Don’t Allow", role: .cancel) { [weak self] in self?.answer(request.id, allow: false) },
                AlertAction("Allow", isDefault: true) { [weak self] in self?.answer(request.id, allow: true) },
            ],
        )
        shown = (request.id, alert)
        alert.present(in: window)
    }

    private func answer(_ id: UInt64, allow: Bool) {
        answered.insert(id)
        if shown?.requestID == id {
            shown = nil
        }
        Task { await MCPServerControl.answer(id, allow: allow) }
    }
}
