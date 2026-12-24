//
//  NewTabMenu.swift
//  iGhostVT
//

import SwiftUI

/// Opens a directory/device menu for a new tab, or acts as a plain button when there is nothing to choose between.
struct NewTabMenu<Label: View>: View {
    @ObservedObject var tabManager: TabManager
    var scope: NewTabMenuScope = .allDevices
    var onOpen: () -> Void = {}
    var popoverArrowEdge: Edge = .top
    @ViewBuilder var label: () -> Label

    @ObservedObject private var recents = RecentDirectoryStore.shared
    @ObservedObject private var remoteHosts = RemoteHostDirectory.shared
    @ObservedObject private var remoteSessions = RemoteSessionCatalog.shared
    #if targetEnvironment(macCatalyst)
        @State private var isShowingPicker = false
    #endif

    var body: some View {
        let choices = NewTabDirectoryChoices(tabManager: tabManager)
        if let origin = choices.plainOrigin(for: scope) {
            Button {
                tabManager.newTab(origin)
                onOpen()
            } label: {
                label()
            }
            .accessibilityLabel(controlLabel)
        } else {
            #if targetEnvironment(macCatalyst)
                Button {
                    isShowingPicker = true
                } label: {
                    label()
                }
                .accessibilityLabel(controlLabel)
                .newTabPicker(
                    isPresented: $isShowingPicker,
                    tabManager: tabManager,
                    arrowEdge: popoverArrowEdge,
                    scope: pickerScope,
                    onOpen: onOpen,
                )
            #else
                // UIKit menu built on open so remote sessions are fresh instead of last-render state.
                label()
                    .accessibilityHidden(true)
                    .overlay(NewTabMenuAnchor(tabManager: tabManager, onOpen: onOpen))
            #endif
        }
    }

    #if targetEnvironment(macCatalyst)
        private var pickerScope: NewTabPickerContent.Scope {
            switch scope {
            case .allDevices: .all
            case .device(hostID: nil): .local
            case let .device(hostID?): .host(hostID)
            }
        }
    #endif

    private var controlLabel: Text {
        if scope == .allDevices {
            Text("New Tab")
        } else {
            Text("New Terminal", comment: "Menu item: a fresh shell on another device")
        }
    }
}

extension View {
    /// Captures New Tab rows on press-down, before the ⋯ menu opens.
    func takesNewTabRows(_ rows: NewTabMenuRows, from tabManager: TabManager) -> some View {
        modifier(NewTabRowsTaker(rows: rows, tabManager: tabManager))
    }
}

private struct NewTabRowsTaker: ViewModifier {
    let rows: NewTabMenuRows
    let tabManager: TabManager
    @State private var isTouching = false

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !isTouching else { return }
                    isTouching = true
                    rows.take(from: tabManager)
                }
                .onEnded { _ in isTouching = false },
        )
    }
}

#if !targetEnvironment(macCatalyst)
    /// New Tab inside the ⋯ SwiftUI menu.
    /// Reads snapshotted `rows`; live updates rebuild and close an open UIKit submenu.
    struct NewTabSubmenu: View {
        @ObservedObject var tabManager: TabManager
        @ObservedObject var rows: NewTabMenuRows

        var body: some View {
            let choices = rows.choices ?? NewTabDirectoryChoices(tabManager: tabManager)
            if choices.isEmpty {
                Button(action: { tabManager.newTab() }) { label }
            } else {
                Menu {
                    NewTabMenuContent(tabManager: tabManager, choices: choices)
                } label: {
                    label
                }
            }
        }

        private var label: some View {
            Label("New Tab", systemImage: "plus")
        }
    }

    struct NewTabMenuContent: View {
        let tabManager: TabManager
        let choices: NewTabDirectoryChoices

        var body: some View {
            if !AppEdition.isRemoteOnly {
                Section {
                    // Keyed apart from the keyboard Home key ("Pos1", "Début" in other languages).
                    row(
                        String(
                            localized: "Home (directory)",
                            comment: "Menu item: opens a terminal in the home directory; the English text is “Home”",
                        ),
                        systemImage: "house",
                        origin: .home,
                    )
                }
            }
            if !choices.openTabs.isEmpty {
                Section {
                    ForEach(choices.openTabs) { tab in
                        // By session ID so the daemon reads the live directory on open.
                        row(tab.directory.label, systemImage: "macwindow", origin: .session(tab.sessionID))
                    }
                } header: {
                    Text("Open Tabs")
                }
            }
            if !choices.recents.isEmpty {
                Section {
                    ForEach(choices.recents, id: \.path) { directory in
                        row(directory.name, systemImage: "clock", origin: .directory(directory))
                    }
                } header: {
                    Text("Recent")
                }
            }
            if !choices.remoteHosts.isEmpty {
                Section {
                    ForEach(choices.remoteHosts) { host in
                        if let unavailable = choices.unavailableText(for: host) {
                            let title = "\(host.displayName) — \(unavailable)"
                            Button {} label: {
                                SwiftUI.Label(title, systemImage: "network")
                            }
                            .disabled(true)
                        } else {
                            Menu {
                                remoteHostRows(host)
                            } label: {
                                SwiftUI.Label(host.displayName, systemImage: "network")
                            }
                        }
                    }
                } header: {
                    if !AppEdition.isRemoteOnly {
                        Text("Other Devices")
                    }
                }
            }
        }

        @ViewBuilder
        private func remoteHostRows(_ host: PairedRemoteHost) -> some View {
            row(
                String(localized: "New Terminal", comment: "Menu item: a fresh shell on another device"),
                systemImage: "plus",
                origin: .remote(hostID: host.id),
            )
            let recents = choices.remoteRecents[host.id] ?? []
            let listing = choices.listing(of: host)
            let sessions = choices.sessions(on: host)
            if !sessions.isEmpty {
                let closed = sessions.filter { !tabManager.hasOpenRemoteSession($0, on: host) }
                Button {
                    for session in closed {
                        tabManager.openRemoteTab(attachingTo: session.id, hostID: host.id)
                    }
                } label: {
                    SwiftUI.Label("Open All", systemImage: "square.stack")
                }
                .disabled(closed.isEmpty)
            }
            if let status = RemoteSessionCatalog.statusText(listing) {
                Section {
                    Button {} label: {
                        Text(verbatim: status)
                    }
                    .disabled(true)
                }
            } else if !sessions.isEmpty {
                Section {
                    remoteSessionRows(sessions, on: host)
                } header: {
                    Text("Open Terminals")
                }
            }
            if !recents.isEmpty {
                Section {
                    remoteRecentRows(recents, on: host)
                } header: {
                    Text("Recent")
                }
            }
        }

        private func remoteRecentRows(_ recents: [TerminalDirectory], on host: PairedRemoteHost) -> some View {
            ForEach(recents, id: \.path) { directory in
                row(
                    directory.name,
                    systemImage: "clock",
                    origin: .remote(hostID: host.id, directory: directory),
                )
            }
        }

        private func remoteSessionRows(
            _ sessions: [XPCDaemonTransport.SessionSummary],
            on host: PairedRemoteHost,
        ) -> some View {
            ForEach(sessions) { session in
                Button {
                    tabManager.openRemoteTab(attachingTo: session.id, hostID: host.id)
                } label: {
                    SwiftUI.Label {
                        Text(verbatim: session.menuTitle)
                    } icon: {
                        Image(systemName: tabManager.hasOpenRemoteSession(session, on: host) ? "checkmark" : "terminal")
                    }
                }
            }
        }

        private func row(
            _ title: String,
            systemImage: String,
            origin: TabManager.Origin,
        ) -> some View {
            Button {
                tabManager.newTab(origin)
            } label: {
                SwiftUI.Label {
                    Text(verbatim: title)
                } icon: {
                    Image(systemName: systemImage)
                }
            }
        }
    }
#endif
