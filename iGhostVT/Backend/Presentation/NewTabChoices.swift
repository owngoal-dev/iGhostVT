//
//  NewTabChoices.swift
//  iGhostVT
//

import Combine
import Foundation

/// Which devices a new-tab control offers: all, or one device for a sidebar group's `+`.
enum NewTabMenuScope: Equatable {
    case allDevices
    case device(hostID: String?)
}

@MainActor
final class NewTabMenuRows: ObservableObject {
    @Published private(set) var choices: NewTabDirectoryChoices?

    func take(from tabManager: TabManager) {
        NewTabDirectoryChoices.askRemoteDevices()
        choices = NewTabDirectoryChoices(tabManager: tabManager)
    }
}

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

    /// How recent an answer from a device must be not to ask it again.
    static let answerFreshness: TimeInterval = 5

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

    /// What a new-tab control opens at once because there is nothing to choose between; nil shows the 
    func plainOrigin(for scope: NewTabMenuScope) -> TabManager.Origin? {
        switch scope {
        case .allDevices:
            return isEmpty ? .activeTab : nil
        case .device(hostID: nil):
            return openTabs.isEmpty && recents.isEmpty ? .home : nil
        case let .device(hostID?):
            guard remoteHosts.contains(where: { $0.id == hostID }) else {
                return .remote(hostID: hostID)
            }
            guard case let .listed(sessions)? = remoteListings[hostID],
                  sessions.isEmpty,
                  remoteRecents[hostID, default: []].isEmpty
            else { return nil }
            return .remote(hostID: hostID)
        }
    }

    /// Kicks off session refreshes for reachable paired hosts without triggering browsing when none are paired.
    @MainActor
    static func askRemoteDevices() {
        RemoteHostDirectory.shared.startIfPaired()
        let hosts = RemoteHostDirectory.shared.reachablePaired
            .filter { RemoteHostDirectory.shared.mismatchedVersion(of: $0.id) == nil }
        for host in hosts {
            Task { @MainActor in
                await RemoteSessionCatalog.shared.refresh(hostID: host.id, freshness: answerFreshness)
            }
        }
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

extension XPCDaemonTransport.SessionSummary {
    var menuTitle: String {
        if let title {
            return title
        }
        if let processName, !processName.isEmpty {
            return processName
        }
        return directory?.label ?? String(localized: "Terminal")
    }
}
