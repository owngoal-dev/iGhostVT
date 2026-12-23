//
//  AppMenus.swift
//  iGhostVT
//

import UIKit

/// Main-menu actions resolved through the responder chain by `TerminalWindow`.
@MainActor
@objc protocol AppCommandResponder {
    func newTab(_ sender: Any?)
    func newWindow(_ sender: Any?)
    func closeTab(_ sender: Any?)
    func closeWindow(_ sender: Any?)
    func exportTabText(_ sender: Any?)
    func showSettings(_ sender: Any?)
    func toggleTabSidebar(_ sender: Any?)
    func toggleTabSwitcher(_ sender: Any?)
    func increaseFontSize(_ sender: Any?)
    func decreaseFontSize(_ sender: Any?)
    func resetFontSize(_ sender: Any?)
    func clearScreen(_ sender: Any?)
    func showNextTab(_ sender: Any?)
    func showPreviousTab(_ sender: Any?)
    /// `propertyList` is the tab index, or `AppMenus.lastTabIndex` for the last tab.
    func selectTab(_ sender: Any?)
    func toggleTabLock(_ sender: Any?)
    func toggleKeyboardLock(_ sender: Any?)
    func findInTerminal(_ sender: Any?)
    func findNextMatch(_ sender: Any?)
    func findPreviousMatch(_ sender: Any?)
    func findSelection(_ sender: Any?)
}

@MainActor
enum AppMenus {
    nonisolated static let lastTabIndex = -1

    static func install(into builder: UIMenuBuilder) {
        removeReplacedItems(from: builder)
        KeyShortcuts.systemChords = systemChords(in: builder)
        installFileMenu(into: builder)
        installFindMenu(into: builder)
        installSettings(into: builder)
        #if targetEnvironment(macCatalyst)
            installUpdateCheck(into: builder)
        #endif
        installViewMenu(into: builder)
        installWindowMenu(into: builder)
    }

    /// Must run before inserts; `UIMenuBuilder` drops any inserted group conflicting with a system item's key.
    private static func removeReplacedItems(from builder: UIMenuBuilder) {
        var removed: [UIMenu.Identifier] = [.newScene, .close, .open, .openRecent, .sidebar]
        if #available(iOS 16.0, *) {
            removed.append(.document)
        }
        for identifier in removed where builder.menu(for: identifier) != nil {
            builder.remove(menu: identifier)
        }
        for identifier in [UIMenu.Identifier.find, .preferences] where builder.menu(for: identifier) != nil {
            builder.replaceChildren(ofMenu: identifier) { _ in [] }
        }
    }

    private static func systemChords(in builder: UIMenuBuilder) -> [KeyChord: String] {
        guard let root = builder.menu(for: .root) else { return [:] }
        var found: [KeyChord: String] = [:]
        var pending: [UIMenuElement] = [root]
        while let element = pending.popLast() {
            if let menu = element as? UIMenu {
                pending.append(contentsOf: menu.children)
            } else if let command = element as? UIKeyCommand, let input = command.input {
                found[
                    KeyChord(keyCommandInput: input, KeyChord.Modifiers(command.modifierFlags)).normalized
                ] = command.title
            }
        }
        return found
    }

    // MARK: - File

    private static func installFileMenu(into builder: UIMenuBuilder) {
        let newGroup = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.file.new"),
            options: .displayInline,
            children: [
                command(#selector(AppCommandResponder.newTab(_:))),
                hidden(#selector(AppCommandResponder.newTab(_:))),
                remoteTabMenu(),
                command(#selector(AppCommandResponder.newWindow(_:))),
            ].compactMap(\.self),
        )
        let closeGroup = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.file.close"),
            options: .displayInline,
            children: [
                command(#selector(AppCommandResponder.closeTab(_:))),
                command(#selector(AppCommandResponder.closeWindow(_:))),
            ],
        )
        let exportGroup = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.file.export"),
            options: .displayInline,
            children: [
                command(#selector(AppCommandResponder.exportTabText(_:))),
            ],
        )
        builder.insertChild(newGroup, atStartOfMenu: .file)
        builder.insertSibling(closeGroup, afterMenu: newGroup.identifier)
        builder.insertSibling(exportGroup, afterMenu: closeGroup.identifier)
    }

    /// Completed synchronously (late fulfillment crashes); `RemoteSessionCatalog` triggers
    /// `setNeedsRebuild` on changes because Catalyst caches the first answer.
    private static func remoteTabMenu() -> UIMenu {
        let devices = UIDeferredMenuElement.uncached { completion in
            MainActor.assumeIsolated {
                NewTabMenuElements.askRemoteDevices()
                completion(remoteTabMenuItems())
            }
        }
        return UIMenu(
            title: String(localized: "New Tab on Device"),
            image: UIImage(systemName: "network"),
            identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.file.newRemote"),
            children: [devices],
        )
    }

    private static func remoteTabMenuItems() -> [UIMenuElement] {
        let hosts = RemoteHostDirectory.shared.paired
        guard !hosts.isEmpty else {
            return [
                UIAction(
                    title: String(localized: "No Paired Devices Nearby"),
                    attributes: .disabled,
                ) { _ in },
                UIAction(
                    title: String(localized: "Remote Access Settings…"),
                    image: UIImage(systemName: "gearshape"),
                ) { _ in
                    UIApplication.shared.sendAction(
                        #selector(AppCommandResponder.showSettings(_:)),
                        to: nil,
                        from: nil,
                        for: nil,
                    )
                },
            ]
        }
        let tabManagers = ShortcutBridge.tabManagers()
        return NewTabMenuElements.remoteHostElements(
            hosts: hosts,
            isOpenHere: { host, session in
                tabManagers.contains { manager in
                    manager.tabs.contains { $0.remoteHostID == host.id && $0.remoteSessionID == session.id }
                }
            },
            openFresh: { hostID, directory in
                Task { @MainActor in
                    _ = try? await ShortcutBridge.openRemoteTab(hostID: hostID, directory: directory)
                }
            },
            attach: { hostID, sessionID in
                Task { @MainActor in
                    _ = try? await ShortcutBridge.openRemoteTab(hostID: hostID, attachingTo: sessionID)
                }
            },
        )
    }

    // MARK: - Find

    private static func installFindMenu(into builder: UIMenuBuilder) {
        let commands: [UIMenuElement] = [
            command(#selector(AppCommandResponder.findInTerminal(_:))),
            command(#selector(AppCommandResponder.findNextMatch(_:))),
            command(#selector(AppCommandResponder.findPreviousMatch(_:))),
            command(#selector(AppCommandResponder.findSelection(_:))),
        ]
        if builder.menu(for: .find) != nil {
            builder.replaceChildren(ofMenu: .find) { _ in commands }
        } else if builder.menu(for: .edit) != nil {
            builder.insertChild(
                UIMenu(
                    title: String(localized: "Find (field)"),
                    identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.edit.find"),
                    children: commands,
                ),
                atEndOfMenu: .edit,
            )
        }
    }

    // MARK: - Settings

    private static func installSettings(into builder: UIMenuBuilder) {
        let settings = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.settings"),
            options: .displayInline,
            children: [
                command(#selector(AppCommandResponder.showSettings(_:))),
            ],
        )
        if builder.menu(for: .preferences) != nil {
            builder.replace(menu: .preferences, with: settings)
        } else if builder.menu(for: .about) != nil {
            builder.insertSibling(settings, afterMenu: .about)
        } else {
            builder.insertChild(settings, atStartOfMenu: .application)
        }
    }

    #if targetEnvironment(macCatalyst)
        private static func installUpdateCheck(into builder: UIMenuBuilder) {
            let check = UICommand(
                title: String(localized: "Check for Updates… (menu)"),
                action: #selector(AppDelegate.checkForUpdates(_:)),
            )
            if builder.menu(for: .about) != nil {
                builder.replaceChildren(ofMenu: .about) { $0 + [check] }
            } else {
                builder.insertChild(
                    UIMenu(title: "", options: .displayInline, children: [check]),
                    atStartOfMenu: .application,
                )
            }
        }
    #endif

    // MARK: - View

    private static func installViewMenu(into builder: UIMenuBuilder) {
        let chrome = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.view.chrome"),
            options: .displayInline,
            children: [
                command(#selector(AppCommandResponder.toggleTabSidebar(_:))),
                hidden(#selector(AppCommandResponder.toggleTabSidebar(_:))),
                command(#selector(AppCommandResponder.toggleTabSwitcher(_:))),
            ].compactMap(\.self),
        )
        let text = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.view.text"),
            options: .displayInline,
            children: [
                command(#selector(AppCommandResponder.increaseFontSize(_:))),
                hidden(#selector(AppCommandResponder.increaseFontSize(_:))),
                command(#selector(AppCommandResponder.decreaseFontSize(_:))),
                command(#selector(AppCommandResponder.resetFontSize(_:))),
            ].compactMap(\.self),
        )
        let screen = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.view.screen"),
            options: .displayInline,
            children: [
                command(#selector(AppCommandResponder.clearScreen(_:))),
            ],
        )
        builder.insertChild(chrome, atStartOfMenu: .view)
        builder.insertSibling(text, afterMenu: chrome.identifier)
        builder.insertSibling(screen, afterMenu: text.identifier)
    }

    // MARK: - Window

    private static func installWindowMenu(into builder: UIMenuBuilder) {
        var gotoChildren: [UIMenuElement] = (1 ... KeyShortcuts.numberedTabCount).map { number in
            command(#selector(AppCommandResponder.selectTab(_:)), propertyList: number - 1)
        }
        gotoChildren.append(command(#selector(AppCommandResponder.selectTab(_:)), propertyList: lastTabIndex))
        let navigation = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.window.tabs"),
            options: .displayInline,
            children: [
                command(#selector(AppCommandResponder.showPreviousTab(_:))),
                hidden(#selector(AppCommandResponder.showPreviousTab(_:))),
                command(#selector(AppCommandResponder.showNextTab(_:))),
                hidden(#selector(AppCommandResponder.showNextTab(_:))),
                UIMenu(
                    title: NSLocalizedString("Go to Tab", comment: "Menu: submenu listing tab positions"),
                    identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.window.goto"),
                    children: gotoChildren,
                ),
            ].compactMap(\.self),
        )
        var lockChildren: [UIMenuElement] = [
            command(#selector(AppCommandResponder.toggleTabLock(_:))),
        ]
        #if !targetEnvironment(macCatalyst)
            lockChildren.append(command(#selector(AppCommandResponder.toggleKeyboardLock(_:))))
        #endif
        let locks = UIMenu(
            title: "",
            identifier: UIMenu.Identifier("wiki.qaq.iGhostVT.window.locks"),
            options: .displayInline,
            children: lockChildren,
        )
        builder.insertChild(navigation, atStartOfMenu: .window)
        builder.insertSibling(locks, afterMenu: navigation.identifier)
    }

    // MARK: - Helpers

    private static func command(_ action: Selector, propertyList: Int? = nil) -> UICommand {
        let shortcut = KeyShortcuts.shortcut(action, propertyList: propertyList)
        guard let chord = shortcut.chord else {
            return UICommand(title: shortcut.title, action: action, propertyList: propertyList)
        }
        return UIKeyCommand(
            title: shortcut.title,
            action: action,
            input: chord.keyCommandInput,
            modifierFlags: chord.modifiers.keyModifierFlags,
            propertyList: propertyList,
        )
    }

    /// Distinguishes hidden alias commands so `UIMenuBuilder` accepts duplicate action selectors.
    static let aliasPropertyList = "alias"

    private static func hidden(_ action: Selector) -> UIKeyCommand? {
        let shortcut = KeyShortcuts.alias(action)
        guard let chord = shortcut.chord else { return nil }
        return UIKeyCommand(
            title: "",
            action: action,
            input: chord.keyCommandInput,
            modifierFlags: chord.modifiers.keyModifierFlags,
            propertyList: aliasPropertyList,
            attributes: .hidden,
        )
    }
}
