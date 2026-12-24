//
//  RemoteDevicesMenu.swift
//  iGhostVT
//

import AppKit

/// File ▸ New Tab on Device: each paired device with the terminals it had when the menu opened. Never filled in later:
/// an open menu that changes moves rows from under the pointer.
@MainActor
final class RemoteDevicesMenu: NSObject, NSMenuDelegate {
    private static let answerFreshness: TimeInterval = 5

    func menuNeedsUpdate(_ menu: NSMenu) {
        askDevices()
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

    /// For the next time the menu opens. Browses the network only once something is paired.
    private func askDevices() {
        let directory = RemoteHostDirectory.shared
        directory.startIfPaired()
        for host in directory.reachablePaired where directory.mismatchedVersion(of: host.id) == nil {
            Task {
                await RemoteSessionCatalog.shared.refresh(hostID: host.id, freshness: Self.answerFreshness)
            }
        }
    }

    private func items() -> [NSMenuItem] {
        let hosts = RemoteHostDirectory.shared.paired
        guard !hosts.isEmpty else {
            let settings = NSMenuItem(
                title: String(localized: "Remote Access Settings…"),
                action: #selector(AppCommandResponder.showSettings(_:)),
                keyEquivalent: "",
            )
            settings.image = Self.image("gearshape")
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
            submenu.items = terminals(of: host, listing: listing)
            item.submenu = submenu
        }
        item.image = Self.image("network")
        return item
    }

    private func terminals(of host: PairedRemoteHost, listing: RemoteSessionCatalog.Listing) -> [NSMenuItem] {
        var items: [NSMenuItem] = [
            ActionItem(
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
                ActionItem(directory.name, "clock") { Self.openFresh(on: host, in: directory) }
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
        let openAll = ActionItem(String(localized: "Open All"), "square.stack", isOn: !closed.isEmpty) {
            closed.forEach { Self.attach($0, on: host) }
        }
        return [openAll] + Self.section(String(localized: "Open Terminals")) + sessions.map { session in
            ActionItem(session.menuTitle, open.contains(session.id) ? "checkmark" : "terminal") {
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

    private static func section(_ title: String) -> [NSMenuItem] {
        [.separator(), disabled(title)]
    }

    private static func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    fileprivate static func image(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }
}

private final class ActionItem: NSMenuItem, NSMenuItemValidation {
    private let run: @MainActor () -> Void
    private let isOn: Bool

    init(_ title: String, _ image: String, isOn: Bool = true, run: @escaping @MainActor () -> Void) {
        self.run = run
        self.isOn = isOn
        super.init(title: title, action: #selector(perform(_:)), keyEquivalent: "")
        target = self
        self.image = RemoteDevicesMenu.image(image)
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func validateMenuItem(_: NSMenuItem) -> Bool {
        isOn
    }

    @objc private func perform(_: Any?) {
        run()
    }
}
