//
//  SettingsSheet.swift
//  iGhostVT
//

import Combine
import SwiftUI
import UIKit

#if targetEnvironment(macCatalyst)
    @MainActor
    enum SettingsSheet {
        static let remoteAccessRequest = CurrentValueSubject<Bool, Never>(false)
    }
#else
    /// iPhone and iPad settings sheet, stacking one section per file under `Sections/`.
    struct SettingsSheet: View {
        @Environment(\.dismiss) private var dismiss
        @State private var isShowingRemoteAccess = false
        /// Value subject so a sheet appearing after `WindowInterfaceState.showRemoteAccess` still opens Remote Access.
        static let remoteAccessRequest = CurrentValueSubject<Bool, Never>(false)

        var body: some View {
            NavigationView {
                Form {
                    AppearanceSettingsSection()
                    SessionSettingsSection()
                    KeyboardSettingsSection()
                    AboutSettingsSection()
                }
                // Outside Form rows: lazy rows not scrolled into view cannot activate a NavigationLink.
                .background(
                    NavigationLink(isActive: $isShowingRemoteAccess) {
                        RemoteAccessView()
                    } label: {
                        EmptyView()
                    },
                )
                .onReceive(RelayImport.pending) { request in
                    if request != nil, RelayImport.remoteAccessOnScreen == 0 {
                        isShowingRemoteAccess = true
                    }
                }
                .onReceive(Self.remoteAccessRequest) { requested in
                    guard requested else { return }
                    Self.remoteAccessRequest.send(false)
                    if RelayImport.remoteAccessOnScreen == 0 {
                        isShowingRemoteAccess = true
                    }
                }
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        SettingsCloseButton {
                            dismiss()
                        }
                        .fixedSize()
                    }
                }
            }
            .navigationViewStyle(.stack)
            // Mounted on the sheet so one prompt handles relay imports at any navigation depth.
            .relayImportPrompt()
        }
    }

    private struct SettingsCloseButton: UIViewRepresentable {
        let action: () -> Void

        func makeUIView(context _: Context) -> UIButton {
            UIButton(type: .close, primaryAction: UIAction { _ in action() })
        }

        func updateUIView(_: UIButton, context _: Context) {}
    }
#endif
