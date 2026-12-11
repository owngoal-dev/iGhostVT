//
//  MacMCPServerSheet.swift
//  iGhostVT
//

import SwiftUI

#if targetEnvironment(macCatalyst)

    /// MCP server details sheet in the Mac Advanced pane (copyable addresses, authorized count, Forget All).
    struct MacMCPServerSheet: View {
        @ObservedObject var model: MCPServerModel
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            VStack(alignment: .leading, spacing: DS.Padding.l) {
                Text("MCP Server")
                    .font(DS.Font.labelEmphasis)
                MacSettingsRow("Address", labelWidth: Self.labelWidth, alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: DS.Padding.xs) {
                        ForEach(model.addresses, id: \.self) { address in
                            MCPAddressText(address: address) { model.copy(address) }
                                .help("Click to Copy")
                        }
                    }
                }
                MacSettingsRow("Authorized Apps", labelWidth: Self.labelWidth) {
                    Text(model.status.authorizedClients.formatted())
                } details: {
                    MacSettingsNote("Forgotten apps must be approved again.")
                }
                HStack {
                    Button("Forget All") { model.forgetClients() }
                        .disabled(model.status.authorizedClients == 0)
                    Spacer()
                    Button("Done") { dismiss() }
                }
            }
            .padding(DS.Padding.xl)
            // As wide as the address wants, within what a sheet on the
            // settings window can be.
            .frame(minWidth: 420, maxWidth: 560)
            .fittedSheet()
        }

        /// The pane's column is half the sheet; the address needs the room.
        private static let labelWidth: CGFloat = 110
    }

#endif
