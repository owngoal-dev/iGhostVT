//
//  NewTabMenu.swift
//  iGhostVT
//

import SwiftUI

/// Which devices a new-tab control offers: all, or one device for a sidebar group's `+`.
enum NewTabMenuScope: Equatable {
    case allDevices
    case device(hostID: String?)
}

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
        if let origin = plainOrigin(choices) {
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

    private func plainOrigin(_ choices: NewTabDirectoryChoices) -> TabManager.Origin? {
        switch scope {
        case .allDevices:
            return choices.isEmpty ? .activeTab : nil
        case .device(hostID: nil):
            return choices.openTabs.isEmpty && choices.recents.isEmpty ? .home : nil
        case let .device(hostID?):
            guard choices.remoteHosts.contains(where: { $0.id == hostID }) else {
                return .remote(hostID: hostID)
            }
            guard case let .listed(sessions)? = choices.remoteListings[hostID],
                  sessions.isEmpty,
                  choices.remoteRecents[hostID, default: []].isEmpty
            else { return nil }
            return .remote(hostID: hostID)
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

/// New Tab inside the ⋯ SwiftUI menu.
/// On iOS uses snapshotted `rows` (live updates rebuild and close an open UIKit submenu); on Mac opens `NewTabPicker`.
struct NewTabSubmenu<Label: View>: View {
    @ObservedObject var tabManager: TabManager
    @ObservedObject var rows: NewTabMenuRows
    @ViewBuilder var label: () -> Label

    #if targetEnvironment(macCatalyst)
        @ObservedObject private var recents = RecentDirectoryStore.shared
        @ObservedObject private var remoteHosts = RemoteHostDirectory.shared
        @ObservedObject private var remoteSessions = RemoteSessionCatalog.shared
    #endif

    var body: some View {
        #if targetEnvironment(macCatalyst)
            let choices = NewTabDirectoryChoices(tabManager: tabManager)
        #else
            let choices = rows.choices ?? NewTabDirectoryChoices(tabManager: tabManager)
        #endif
        if choices.isEmpty {
            Button(action: { tabManager.newTab() }, label: label)
        } else {
            #if targetEnvironment(macCatalyst)
                Button {
                    // Wait for the menu to dismiss; presenting a popover mid-dismissal is dropped.
                    DispatchQueue.main.async { rows.isShowingPicker = true }
                } label: {
                    label()
                }
            #else
                Menu {
                    NewTabMenuContent(tabManager: tabManager, choices: choices)
                } label: {
                    label()
                }
            #endif
        }
    }
}

@MainActor
final class NewTabMenuRows: ObservableObject {
    #if targetEnvironment(macCatalyst)
        @Published var isShowingPicker = false
    #else
        @Published private(set) var choices: NewTabDirectoryChoices?

        func take(from tabManager: TabManager) {
            NewTabMenuElements.askRemoteDevices()
            choices = NewTabDirectoryChoices(tabManager: tabManager)
        }
    #endif
}

extension View {
    /// Captures New Tab rows on press-down before the ⋯ menu opens (iOS) or hosts the Mac popover.
    func takesNewTabRows(_ rows: NewTabMenuRows, from tabManager: TabManager) -> some View {
        modifier(NewTabRowsTaker(rows: rows, tabManager: tabManager))
    }
}

private struct NewTabRowsTaker: ViewModifier {
    @ObservedObject var rows: NewTabMenuRows
    let tabManager: TabManager
    #if !targetEnvironment(macCatalyst)
        @State private var isTouching = false
    #endif

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
            content.newTabPicker(isPresented: $rows.isShowingPicker, tabManager: tabManager)
        #else
            content.simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isTouching else { return }
                        isTouching = true
                        rows.take(from: tabManager)
                    }
                    .onEnded { _ in isTouching = false },
            )
        #endif
    }
}

#if !targetEnvironment(macCatalyst)
    struct NewTabMenuContent: View {
        let tabManager: TabManager
        let choices: NewTabDirectoryChoices
        var onOpen: () -> Void = {}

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
                    onOpen()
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
                    onOpen()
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
                onOpen()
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

/// Snapshot of directories, paired hosts, and remote sessions available for a new tab.
struct NewTabDirectoryChoices {
    struct OpenTab: Identifiable {
        var directory: TerminalDirectory
        var sessionID: UInt64

        var id: String {
            directory.path
        }
    }

    var openTabs: [OpenTab]
    var recents: [TerminalDirectory]
    var remoteHosts: [PairedRemoteHost]
    var remoteListings: [String: RemoteSessionCatalog.Listing]
    var remoteRecents: [String: [TerminalDirectory]]

    /// Home is always offered and not counted; a menu with nothing else stays a plain button.
    var isEmpty: Bool {
        openTabs.isEmpty && recents.isEmpty && remoteHosts.isEmpty
    }

    @MainActor
    init(tabManager: TabManager) {
        let store = RecentDirectoryStore.shared
        let remoteSessions = RemoteSessionCatalog.shared
        remoteHosts = RemoteHostDirectory.shared.paired
        remoteListings = Dictionary(uniqueKeysWithValues: remoteHosts.map { host in
            (host.id, remoteSessions.listing(of: host.id))
        })
        remoteRecents = Dictionary(uniqueKeysWithValues: remoteHosts.map { host in
            (host.id, store.menuDirectories(onHost: host.id))
        })
        var rows: [OpenTab] = []
        var listed: Set<String> = []
        // Prefer the active tab's session when multiple tabs share a directory.
        let active = tabManager.activeTab
        let ordered = [active].compactMap(\.self) + tabManager.tabs.filter { $0.id != active?.id }
        for tab in ordered {
            guard let directory = tab.currentDirectory,
                  let sessionID = tab.daemonSessionID,
                  listed.insert(directory.path).inserted,
                  !directory.isHome
            else { continue }
            rows.append(OpenTab(directory: directory, sessionID: sessionID))
        }
        openTabs = rows.sorted {
            $0.directory.label.localizedStandardCompare($1.directory.label) == .orderedAscending
        }
        recents = store.menuDirectories(excluding: listed)
    }

    func listing(of host: PairedRemoteHost) -> RemoteSessionCatalog.Listing {
        remoteListings[host.id] ?? .loading
    }

    func sessions(on host: PairedRemoteHost) -> [XPCDaemonTransport.SessionSummary] {
        if case let .listed(rows) = listing(of: host) { rows } else { [] }
    }

    @MainActor
    func unavailableText(for host: PairedRemoteHost) -> String? {
        Self.unavailableText(for: host, listing: remoteListings[host.id])
    }

    @MainActor
    static func unavailableText(for host: PairedRemoteHost, listing: RemoteSessionCatalog.Listing?) -> String? {
        if let theirs = RemoteHostDirectory.mismatchedVersion(ofHostID: host.id) {
            return RemoteVersionText.needsUpdate(theirs: theirs)
        }
        if listing == .unreachable {
            return RemoteSessionCatalog.statusText(.unreachable)
        }
        return nil
    }
}

extension TabManager {
    func hasOpenRemoteSession(_ session: XPCDaemonTransport.SessionSummary, on host: PairedRemoteHost) -> Bool {
        tabs.contains { $0.remoteHostID == host.id && $0.remoteSessionID == session.id }
    }
}
