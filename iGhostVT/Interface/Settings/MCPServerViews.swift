import SwiftUI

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
