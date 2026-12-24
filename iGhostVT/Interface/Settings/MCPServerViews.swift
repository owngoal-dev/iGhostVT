import SwiftUI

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
