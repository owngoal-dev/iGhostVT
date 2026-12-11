import SwiftUI
import UIKit

/// Controls the MCP server and holds the daemon's consent window open only while this page is visible.
/// Unrenewed windows lapse after a few minutes, and closing the page closes the window and refuses pending requests.
@MainActor
final class MCPServerModel: ObservableObject {
    @Published private(set) var status = MCPServerStatus()
    /// Read again with the status: the address on the network can change
    /// while the page is up.
    @Published private(set) var addresses = MCPServerAddress.all

    private var loop: Task<Void, Never>?
    private weak var window: UIWindow?
    private var alert: AlertViewController?
    private var alertRequestID: UInt64?
    private var answered: Set<UInt64> = []

    func setWindow(_ window: UIWindow?) {
        self.window = window
    }

    func pageAppeared() {
        guard !AppEdition.isRemoteOnly, loop == nil else { return }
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
        let alert = alert
        self.alert = nil
        alertRequestID = nil
        alert?.close()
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
        UIPasteboard.general.string = address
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
        if let id = alertRequestID {
            guard !waiting.contains(where: { $0.id == id }) else { return }
            let stale = alert
            alert = nil
            alertRequestID = nil
            stale?.close()
        }
        guard let request = waiting.first(where: { !answered.contains($0.id) }), let window else { return }
        let name = request.clientName.isEmpty ? String(localized: "An MCP client") : request.clientName
        let alert = AlertViewController(
            title: "“\(name)” Would Like to Use Your Terminals",
            message: "It could run commands and read what your terminals show. Allow it only if \(name) shows the code \(request.spacedCode).",
            actions: [
                AlertAction("Don’t Allow") { [weak self] in self?.answer(request.id, allow: false) },
                AlertAction("Allow", kind: .highlighted) { [weak self] in self?.answer(request.id, allow: true) },
            ],
        )
        self.alert = alert
        alertRequestID = request.id
        alert.present(in: window)
    }

    private func answer(_ id: UInt64, allow: Bool) {
        answered.insert(id)
        if alertRequestID == id {
            alert = nil
            alertRequestID = nil
        }
        Task { await MCPServerControl.answer(id, allow: allow) }
    }
}

#if !targetEnvironment(macCatalyst)
    /// Settings ▸ Advanced ▸ MCP section on iPhone and iPad.
    struct MCPServerSection: View {
        @ObservedObject var model: MCPServerModel

        var body: some View {
            Section {
                Toggle("MCP Server", isOn: Binding(get: { model.status.isEnabled }, set: { model.setEnabled($0) }))
                    .disabled(model.status.isUnavailable)
                if model.status.isEnabled {
                    ForEach(model.addresses, id: \.self) { address in
                        MCPAddressText(address: address) { model.copy(address) }
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    SettingsValueRow(title: "Authorized Apps", value: model.status.authorizedClients.formatted())
                    if model.status.authorizedClients > 0 {
                        Button("Forget All", role: .destructive) { model.forgetClients() }
                    }
                }
            } header: {
                Text("MCP")
                    .font(DS.Font.caption)
            } footer: {
                Text(MCPServerModel.note)
                    .font(DS.Font.detail)
            }
        }
    }
#endif

extension View {
    /// Ties the MCP consent window lifecycle to this view's appearance and hosting window.
    func mcpConsent(model: MCPServerModel, window: Binding<UIWindow?>) -> some View {
        background(WindowReader(window: window))
            .onAppear {
                model.setWindow(window.wrappedValue)
                model.pageAppeared()
            }
            .onChange(of: window.wrappedValue) { model.setWindow($0) }
            .onDisappear { model.pageDisappeared() }
    }
}

extension MCPServerModel {
    /// Under the switch on both platforms.
    static let note: LocalizedStringKey = """
    Lets AI apps on this device and on your local network use your terminals. \
    Keep this page open while you connect a new app, so you can approve it.
    """
}

/// An address that copies itself when tapped or clicked, and can still be
/// selected by hand.
struct MCPAddressText: View {
    let address: String
    let copy: () -> Void

    var body: some View {
        Text(verbatim: address)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: copy)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Copy Address")
    }
}
