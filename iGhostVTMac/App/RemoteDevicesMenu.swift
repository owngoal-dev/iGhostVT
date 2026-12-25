//
//  RemoteDevicesMenu.swift
//  iGhostVT
//

import AppKit

/// File ▸ New Tab on Device: each paired device with the terminals it had when the menu opened. Never filled in later:
/// an open menu that changes moves rows from under the pointer.
@MainActor
final class RemoteDevicesMenu: NSObject, NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        // For the next time it opens.
        NewTabDirectoryChoices.askRemoteDevices()
        menu.items = items()
    }

    /// Without this AppKit fills the menu for every key pressed with a modifier, to look for its key.
    func menuHasKeyEquivalent(
        _: NSMenu,
        for _: NSEvent,
        target _: AutoreleasingUnsafeMutablePointer<AnyObject?>,
        action _: UnsafeMutablePointer<Selector?>,
    ) -> Bool {
        false
    }

    private func items() -> [NSMenuItem] {
        let hosts = RemoteHostDirectory.shared.paired
        guard !hosts.isEmpty else {
            let settings = NSMenuItem(
                title: String(localized: "Remote Access Settings…"),
                action: #selector(AppCommandResponder.showSettings(_:)),
                keyEquivalent: "",
            )
            settings.setSymbol("gearshape")
            return [Self.disabled(String(localized: "No Paired Devices Nearby")), settings]
        }
        return hosts.map(item(for:))
    }

    private func item(for host: PairedRemoteHost) -> NSMenuItem {
        let listing = RemoteSessionCatalog.shared.listing(of: host.id)
        let item: NSMenuItem
        if let unavailable = NewTabDirectoryChoices.unavailableText(for: host, listing: listing) {
            item = Self.disabled(host.displayName)
            if #available(macOS 14.4, *) {
                item.subtitle = unavailable
            } else {
                item.title = "\(host.displayName) — \(unavailable)"
            }
        } else {
            item = NSMenuItem(title: host.displayName, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: host.displayName)
            submenu.autoenablesItems = false
            submenu.items = terminals(of: host, listing: listing)
            item.submenu = submenu
        }
        item.setSymbol("network")
        return item
    }

    private func terminals(of host: PairedRemoteHost, listing: RemoteSessionCatalog.Listing) -> [NSMenuItem] {
        var items: [NSMenuItem] = [
            Self.action(
                String(localized: "New Terminal", comment: "Menu item: a fresh shell on another device"),
                "plus",
            ) { Self.openFresh(on: host) },
        ]
        if case let .listed(sessions) = listing {
            items += openTerminals(sessions, on: host)
        } else if let status = RemoteSessionCatalog.statusText(listing) {
            items += [.separator(), Self.disabled(status)]
        }
        let recents = RecentDirectoryStore.shared.menuDirectories(onHost: host.id)
        if !recents.isEmpty {
            items += Self.section(String(localized: "Recent"))
            items += recents.map { directory in
                Self.action(directory.name, "clock") { Self.openFresh(on: host, in: directory) }
            }
        }
        return items
    }

    private func openTerminals(
        _ sessions: [XPCDaemonTransport.SessionSummary],
        on host: PairedRemoteHost,
    ) -> [NSMenuItem] {
        guard !sessions.isEmpty else { return [] }
        let open = Set(AppWindows.tabManagers().flatMap(\.tabs).filter { $0.remoteHostID == host.id }
            .compactMap(\.remoteSessionID))
        let closed = sessions.filter { !open.contains($0.id) }
        let openAll = Self.action(String(localized: "Open All"), "square.stack") {
            closed.forEach { Self.attach($0, on: host) }
        }
        openAll.isEnabled = !closed.isEmpty
        return [openAll] + Self.section(String(localized: "Open Terminals")) + sessions.map { session in
            Self.action(session.menuTitle, open.contains(session.id) ? "checkmark" : "terminal") {
                Self.attach(session, on: host)
            }
        }
    }

    private static func openFresh(on host: PairedRemoteHost, in directory: TerminalDirectory? = nil) {
        Task {
            _ = try? await ShortcutBridge.openRemoteTab(hostID: host.id, directory: directory)
        }
    }

    private static func attach(_ session: XPCDaemonTransport.SessionSummary, on host: PairedRemoteHost) {
        Task {
            _ = try? await ShortcutBridge.openRemoteTab(hostID: host.id, attachingTo: session.id)
        }
    }

    // MARK: - Items

    private static func action(
        _ title: String,
        _ symbol: String,
        run: @escaping @MainActor () -> Void,
    ) -> NSMenuItem {
        let item = ClosureMenuItem(title, action: run)
        item.setSymbol(symbol)
        return item
    }

    private static func section(_ title: String) -> [NSMenuItem] {
        [.separator(), .header(title)]
    }

    private static func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}
