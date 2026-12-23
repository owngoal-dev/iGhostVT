//
//  SessionSettingsSection.swift
//  iGhostVT
//

import SwiftUI

#if !targetEnvironment(macCatalyst)
    /// Recent directories, Background Activities (`SessionKeepAlive`), and Remote Access.
    /// Ghost Remote leads with Remote Access and omits Background Activities.
    struct SessionSettingsSection: View {
        @ObservedObject private var recents = RecentDirectoryStore.shared
        @AppStorage(SessionKeepAlive.key) private var keepAlive = true
        @AppStorage(SessionKeepAlive.remoteAccessKey) private var heldByRemoteAccess = false

        var body: some View {
            Section {
                if AppEdition.isRemoteOnly {
                    remoteAccessLink
                    Toggle("Recent Directories", isOn: $recents.isEnabled)
                } else {
                    Toggle("Recent Directories", isOn: $recents.isEnabled)
                    Toggle(
                        "Background Activities",
                        isOn: SessionKeepAlive.toggleBinding(
                            keepAlive: $keepAlive,
                            heldByRemoteAccess: heldByRemoteAccess
                        ),
                    )
                    .disabled(heldByRemoteAccess)
                    remoteAccessLink
                }
            } header: {
                Text("Sessions")
                    .font(DS.Font.caption)
            } footer: {
                if !AppEdition.isRemoteOnly {
                    Text(SessionKeepAlive.note(heldByRemoteAccess: heldByRemoteAccess))
                        .font(DS.Font.detail)
                }
            }
        }

        private var remoteAccessLink: some View {
            NavigationLink {
                RemoteAccessView()
            } label: {
                Text("Remote Access")
            }
        }
    }
#endif

extension SessionKeepAlive {
    @MainActor
    static func toggleBinding(keepAlive: Binding<Bool>, heldByRemoteAccess: Bool) -> Binding<Bool> {
        Binding(
            get: { keepAlive.wrappedValue || heldByRemoteAccess },
            set: { keepAlive.wrappedValue = $0 },
        )
    }

    static func note(heldByRemoteAccess: Bool) -> LocalizedStringKey {
        if heldByRemoteAccess {
            """
            Background Activities keeps your sessions running after you quit \
            the app. It stays on while Remote Access is on, so paired devices \
            can reach them.
            """
        } else {
            """
            Background Activities keeps your sessions running after you quit \
            the app. With it off, shells and the tasks they run end when the \
            app quits.
            """
        }
    }
}
