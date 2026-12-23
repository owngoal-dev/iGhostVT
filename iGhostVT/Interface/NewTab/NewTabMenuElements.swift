//
//  NewTabMenuElements.swift
//  iGhostVT
//

#if !targetEnvironment(macCatalyst)
    import SwiftUI
#endif
import UIKit

/// UIKit new-tab menu elements built on open for iOS `+` buttons and Mac File ▸ New Tab on Device.
@MainActor
enum NewTabMenuElements {
    private static let answerFreshness: TimeInterval = 5

    #if !targetEnvironment(macCatalyst)
        private static let refreshWait: TimeInterval = 1.5
        private static let firstAnswerWait: TimeInterval = 6
        private static let answerPoll: UInt64 = 200_000_000

        static func deferred(tabManager: TabManager, onOpen: @escaping () -> Void) -> UIMenuElement {
            UIDeferredMenuElement.uncached { [weak tabManager] completion in
                // Complete synchronously so the top-level menu opens without its own Loading… row.
                MainActor.assumeIsolated {
                    askRemoteDevices()
                    guard let tabManager else {
                        completion([])
                        return
                    }
                    completion(elements(tabManager: tabManager, onOpen: onOpen))
                }
            }
        }

        private static func awaitAnswer(fromHostID hostID: String) async {
            let catalog = RemoteSessionCatalog.shared
            let since = Date(timeIntervalSinceNow: -answerFreshness)
            let hasList = if case .listed = catalog.listing(of: hostID) { true } else { false }
            let deadline = Date(timeIntervalSinceNow: hasList ? refreshWait : firstAnswerWait)
            if RemoteHostDirectory.shared.reachablePaired.contains(where: { $0.id == hostID }) {
                Task { @MainActor in
                    await catalog.refresh(hostID: hostID, freshness: answerFreshness)
                }
            }
            while Date() < deadline, !catalog.hasSettled(hostID, since: since) {
                try? await Task.sleep(nanoseconds: answerPoll)
            }
        }

        static func elements(tabManager: TabManager, onOpen: @escaping () -> Void) -> [UIMenuElement] {
            let choices = NewTabDirectoryChoices(tabManager: tabManager)
            func row(_ title: String, _ systemImage: String, _ origin: TabManager.Origin) -> UIAction {
                UIAction(title: title, image: UIImage(systemName: systemImage)) { [weak tabManager] _ in
                    tabManager?.newTab(origin)
                    onOpen()
                }
            }
            var elements: [UIMenuElement] = []
            if !AppEdition.isRemoteOnly {
                elements.append(UIMenu(title: "", options: .displayInline, children: [
                    row(
                        String(
                            localized: "Home (directory)",
                            comment: "Menu item: opens a terminal in the home directory; the English text is “Home”",
                        ),
                        "house",
                        .home,
                    ),
                ]))
            }
            if !choices.openTabs.isEmpty {
                elements.append(UIMenu(
                    title: String(localized: "Open Tabs"),
                    options: .displayInline,
                    children: choices.openTabs.map { row($0.directory.label, "macwindow", .session($0.sessionID)) },
                ))
            }
            if !choices.recents.isEmpty {
                elements.append(UIMenu(
                    title: String(localized: "Recent"),
                    options: .displayInline,
                    children: choices.recents.map { row($0.name, "clock", .directory($0)) },
                ))
            }
            let hosts = remoteHostElements(
                hosts: choices.remoteHosts,
                isOpenHere: { host, session in
                    tabManager.hasOpenRemoteSession(session, on: host)
                },
                openFresh: { [weak tabManager] hostID, directory in
                    tabManager?.newTab(.remote(hostID: hostID, directory: directory))
                    onOpen()
                },
                attach: { [weak tabManager] hostID, sessionID in
                    tabManager?.openRemoteTab(attachingTo: sessionID, hostID: hostID)
                    onOpen()
                },
            )
            if AppEdition.isRemoteOnly, hosts.count == 1, let host = hosts.first as? UIMenu {
                elements.append(UIMenu(title: host.title, options: .displayInline, children: host.children))
            } else if !hosts.isEmpty {
                let title = AppEdition.isRemoteOnly ? "" : String(localized: "Other Devices")
                elements.append(UIMenu(title: title, options: .displayInline, children: hosts))
            }
            return elements
        }
    #endif

    /// Kicks off session refreshes for reachable paired hosts without triggering browsing when none are paired.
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

    static func remoteHostElements(
        hosts: [PairedRemoteHost],
        isOpenHere: @escaping (PairedRemoteHost, XPCDaemonTransport.SessionSummary) -> Bool,
        openFresh: @escaping (String, TerminalDirectory?) -> Void,
        attach: @escaping (String, UInt64) -> Void,
    ) -> [UIMenuElement] {
        hosts.map { host -> UIMenuElement in
            if let unavailable = NewTabDirectoryChoices.unavailableText(
                for: host,
                listing: RemoteSessionCatalog.shared.listing(of: host.id),
            ) {
                let action = UIAction(
                    title: host.displayName,
                    image: UIImage(systemName: "network"),
                    attributes: .disabled
                ) { _ in }
                if #available(iOS 16.0, *) {
                    action.subtitle = unavailable
                } else {
                    action.title = "\(host.displayName) — \(unavailable)"
                }
                return action
            }
            let fresh = UIAction(
                title: String(localized: "New Terminal", comment: "Menu item: a fresh shell on another device"),
                image: UIImage(systemName: "plus"),
            ) { _ in openFresh(host.id, nil) }
            let recents = RecentDirectoryStore.shared.menuDirectories(onHost: host.id).map { directory in
                UIAction(title: directory.name, image: UIImage(systemName: "clock")) { _ in
                    openFresh(host.id, directory)
                }
            }
            var children: [UIMenuElement] = [fresh]
            children += openTerminals(of: host, isOpenHere: isOpenHere, attach: attach)
            if !recents.isEmpty {
                children.append(UIMenu(title: String(localized: "Recent"), options: .displayInline, children: recents))
            }
            return UIMenu(title: host.displayName, image: UIImage(systemName: "network"), children: children)
        }
    }

    /// On Catalyst, fulfill synchronously from the catalog: fulfilling a deferred UIMenu element
    /// after its NSMenu is rebuilt or closed crashes UIKitMacHelper (`-[UINSMenuController rebuildMenu:]`).
    private static func openTerminals(
        of host: PairedRemoteHost,
        isOpenHere: @escaping (PairedRemoteHost, XPCDaemonTransport.SessionSummary) -> Bool,
        attach: @escaping (String, UInt64) -> Void,
    ) -> [UIMenuElement] {
        #if targetEnvironment(macCatalyst)
            return openTerminalGroup(of: host, isOpenHere: isOpenHere, attach: attach)
        #else
            return [UIDeferredMenuElement.uncached { completion in
                Task { @MainActor in
                    await awaitAnswer(fromHostID: host.id)
                    completion(openTerminalGroup(of: host, isOpenHere: isOpenHere, attach: attach))
                }
            }]
        #endif
    }

    private static func openTerminalGroup(
        of host: PairedRemoteHost,
        isOpenHere: (PairedRemoteHost, XPCDaemonTransport.SessionSummary) -> Bool,
        attach: @escaping (String, UInt64) -> Void,
    ) -> [UIMenuElement] {
        let sessions: [XPCDaemonTransport.SessionSummary]
        switch RemoteSessionCatalog.shared.listing(of: host.id) {
        case let .listed(rows):
            sessions = rows
        case let other:
            guard let status = RemoteSessionCatalog.statusText(other) else { return [] }
            return [UIMenu(title: "", options: .displayInline, children: [
                UIAction(title: status, attributes: .disabled) { _ in },
            ])]
        }
        guard !sessions.isEmpty else { return [] }
        let open: [UIMenuElement] = sessions.map { session in
            UIAction(
                title: session.menuTitle,
                image: UIImage(systemName: isOpenHere(host, session) ? "checkmark" : "terminal"),
            ) { _ in attach(host.id, session.id) }
        }
        let closed = sessions.filter { !isOpenHere(host, $0) }
        let openAll = UIAction(
            title: String(localized: "Open All"),
            image: UIImage(systemName: "square.stack"),
            attributes: closed.isEmpty ? .disabled : [],
        ) { _ in
            for session in closed {
                attach(host.id, session.id)
            }
        }
        return [openAll, UIMenu(title: String(localized: "Open Terminals"), options: .displayInline, children: open)]
    }
}

#if !targetEnvironment(macCatalyst)
    struct NewTabMenuAnchor: UIViewRepresentable {
        let tabManager: TabManager
        let onOpen: () -> Void

        func makeUIView(context _: Context) -> UIButton {
            let button = UIButton(type: .custom)
            button.showsMenuAsPrimaryAction = true
            button.accessibilityLabel = String(localized: "New Tab")
            return button
        }

        func updateUIView(_ button: UIButton, context _: Context) {
            button.menu = UIMenu(children: [NewTabMenuElements.deferred(tabManager: tabManager, onOpen: onOpen)])
        }
    }
#endif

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
