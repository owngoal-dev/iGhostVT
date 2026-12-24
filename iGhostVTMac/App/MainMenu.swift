//
//  MainMenu.swift
//  iGhostVT
//

import AppKit

/// The menu bar. Its commands go up the responder chain to the terminal window in front, then to `AppDelegate`.
@MainActor
enum MainMenu {
    private typealias R = AppCommandResponder

    private static var commands: [(item: NSMenuItem, shortcut: KeyShortcut)] = []
    /// Copy, Quit and the like, whose keys nobody can change.
    private static var standardItems: [KeyChord: NSMenuItem] = [:]
    private static let devices = RemoteDevicesMenu()

    static func install() {
        commands = []
        let menu = NSMenu()
        for submenu in [appMenu(), fileMenu(), editMenu(), viewMenu(), windowMenu(), helpMenu()] {
            menu.addItem(holding(submenu))
        }
        standardItems = itemsWithKeys(in: menu)
        KeyShortcuts.systemChords = standardItems.mapValues(\.title)
        updateShortcuts()
        NSApp.mainMenu = menu
    }

    /// The menu itself never changes, only the keys printed in it.
    static func updateShortcuts() {
        for (item, shortcut) in commands {
            let chord = shortcut.chord
            item.keyEquivalent = chord?.keyEquivalent ?? ""
            item.keyEquivalentModifierMask = chord?.modifierFlags ?? []
            // A key someone chose is the key they pressed, whatever their layout.
            item.allowsAutomaticKeyEquivalentLocalization = !shortcut.isCustomized
        }
    }

    /// Runs the command `event` is the key of. True for one that is off right now as well: an app shortcut is never
    /// typed into the terminal.
    @discardableResult
    static func perform(_ event: NSEvent) -> Bool {
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true {
            return true
        }
        guard let shortcut = KeyShortcuts.shortcut(for: event),
              let item = commands.first(where: {
                  $0.shortcut.id == shortcut.id && $0.shortcut.isHidden == shortcut.isHidden
              })?.item
        else { return false }
        item.menu?.update()
        if item.isEnabled, let action = item.action {
            NSApp.sendAction(action, to: nil, from: item)
        }
        return true
    }

    /// Whether `event` is the key of a standard item that is off, as Copy is with nothing selected. The menu would take
    /// it all the same.
    static func isKeyOfStandardItemThatIsOff(_ event: NSEvent) -> Bool {
        guard let key = event.characters(byApplyingModifiers: .command) else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard let item = standardItems[KeyChord(keyEquivalent: key, modifiers).normalized] else { return false }
        item.menu?.update()
        return !item.isEnabled
    }

    private static func itemsWithKeys(in menu: NSMenu) -> [KeyChord: NSMenuItem] {
        var items: [KeyChord: NSMenuItem] = [:]
        for item in menu.items {
            if let submenu = item.submenu {
                items.merge(itemsWithKeys(in: submenu)) { first, _ in first }
            } else if !item.keyEquivalent.isEmpty {
                items[KeyChord(keyEquivalent: item.keyEquivalent, item.keyEquivalentModifierMask).normalized] = item
            }
        }
        return items
    }

    // MARK: - The menus

    private static func appMenu() -> NSMenu {
        let name = AppEdition.displayName
        let services = NSMenu(title: String(localized: "Services", table: "MainMenu"))
        NSApp.servicesMenu = services
        return menu("", [
            [
                standard(
                    String(localized: "About \(name)", table: "MainMenu"),
                    #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                ),
                standard(String(localized: "Check for Updates… (menu)"), #selector(AppDelegate.checkForUpdates(_:))),
            ],
            [command(#selector(R.showSettings(_:)))],
            [holding(services)],
            [
                standard(
                    String(localized: "Hide \(name)", table: "MainMenu"),
                    #selector(NSApplication.hide(_:)),
                    "h",
                ),
                standard(
                    String(localized: "Hide Others", table: "MainMenu"),
                    #selector(NSApplication.hideOtherApplications(_:)),
                    "h",
                    [.command, .option],
                ),
                standard(
                    String(localized: "Show All", table: "MainMenu"),
                    #selector(NSApplication.unhideAllApplications(_:)),
                ),
            ],
            [
                standard(
                    String(localized: "Quit \(name)", table: "MainMenu"),
                    #selector(NSApplication.terminate(_:)),
                    "q",
                ),
            ],
        ])
    }

    private static func fileMenu() -> NSMenu {
        let onDevice = NSMenu(title: String(localized: "New Tab on Device"))
        onDevice.delegate = devices
        return menu(String(localized: "File", table: "MainMenu"), [
            [
                command(#selector(R.newTab(_:))),
                alias(#selector(R.newTab(_:))),
                holding(onDevice),
                command(#selector(R.newWindow(_:))),
            ],
            [
                command(#selector(R.closeTab(_:))),
                command(#selector(R.closeWindow(_:))),
            ],
            [command(#selector(R.exportTabText(_:)))],
        ])
    }

    private static func editMenu() -> NSMenu {
        let find = menu(String(localized: "Find (field)"), [[
            command(#selector(R.findInTerminal(_:))),
            command(#selector(R.findNextMatch(_:))),
            command(#selector(R.findPreviousMatch(_:))),
            command(#selector(R.findSelection(_:))),
        ]])
        return menu(String(localized: "Edit", table: "MainMenu"), [
            [
                standard(String(localized: "Undo", table: "MainMenu"), Selector(("undo:")), "z"),
                standard(String(localized: "Redo", table: "MainMenu"), Selector(("redo:")), "z", [.command, .shift]),
            ],
            [
                standard(String(localized: "Cut", table: "MainMenu"), #selector(NSText.cut(_:)), "x"),
                standard(String(localized: "Copy", table: "MainMenu"), #selector(NSText.copy(_:)), "c"),
                standard(String(localized: "Paste", table: "MainMenu"), #selector(NSText.paste(_:)), "v"),
                standard(String(localized: "Delete", table: "MainMenu"), #selector(NSText.delete(_:))),
                standard(String(localized: "Select All", table: "MainMenu"), #selector(NSText.selectAll(_:)), "a"),
            ],
            [holding(find)],
        ])
    }

    private static func viewMenu() -> NSMenu {
        menu(String(localized: "View", table: "MainMenu"), [
            [
                command(#selector(R.toggleTabSidebar(_:))),
                alias(#selector(R.toggleTabSidebar(_:))),
                command(#selector(R.toggleTabSwitcher(_:))),
            ],
            [
                command(#selector(R.increaseFontSize(_:))),
                alias(#selector(R.increaseFontSize(_:))),
                command(#selector(R.decreaseFontSize(_:))),
                command(#selector(R.resetFontSize(_:))),
            ],
            [command(#selector(R.clearScreen(_:)))],
            [
                standard(
                    String(localized: "Enter Full Screen", table: "MainMenu"),
                    #selector(NSWindow.toggleFullScreen(_:)),
                    "f",
                    [.command, .control],
                ),
            ],
        ])
    }

    private static func windowMenu() -> NSMenu {
        let positions = Array(0 ..< KeyShortcuts.numberedTabCount) + [KeyShortcuts.lastTabIndex]
        let goToTab = menu(NSLocalizedString("Go to Tab", comment: "Menu: submenu listing tab positions"), [
            positions.map { command(#selector(R.selectTab(_:)), propertyList: $0) },
        ])
        let windows = menu(String(localized: "Window", table: "MainMenu"), [
            [
                command(#selector(R.showPreviousTab(_:))),
                alias(#selector(R.showPreviousTab(_:))),
                command(#selector(R.showNextTab(_:))),
                alias(#selector(R.showNextTab(_:))),
                holding(goToTab),
            ],
            [command(#selector(R.toggleTabLock(_:)))],
            [
                standard(
                    String(localized: "Minimize", table: "MainMenu"),
                    #selector(NSWindow.performMiniaturize(_:)),
                    "m",
                ),
                standard(String(localized: "Zoom", table: "MainMenu"), #selector(NSWindow.performZoom(_:))),
            ],
            [
                standard(
                    String(localized: "Bring All to Front", table: "MainMenu"),
                    #selector(NSApplication.arrangeInFront(_:)),
                ),
            ],
        ])
        NSApp.windowsMenu = windows
        return windows
    }

    private static func helpMenu() -> NSMenu {
        let help = menu(String(localized: "Help", table: "MainMenu"), [[
            standard(
                String(localized: "\(AppEdition.displayName) Help", table: "MainMenu"),
                #selector(NSApplication.showHelp(_:)),
                "?",
            ),
        ]])
        NSApp.helpMenu = help
        return help
    }

    // MARK: - Items

    private static func menu(_ title: String, _ groups: [[NSMenuItem]]) -> NSMenu {
        let menu = NSMenu(title: title)
        for (index, group) in groups.enumerated() {
            if index > 0 {
                menu.addItem(.separator())
            }
            group.forEach(menu.addItem)
        }
        return menu
    }

    private static func holding(_ submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private static func standard(
        _ title: String,
        _ action: Selector,
        _ key: String = "",
        _ modifiers: NSEvent.ModifierFlags = .command,
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static func command(_ action: Selector, propertyList: Int? = nil) -> NSMenuItem {
        let shortcut = KeyShortcuts.shortcut(action, propertyList: propertyList)
        let item = NSMenuItem(title: shortcut.title, action: action, keyEquivalent: "")
        item.representedObject = propertyList
        commands.append((item, shortcut))
        return item
    }

    /// A second key for a command. The command tells it by its being hidden.
    private static func alias(_ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        commands.append((item, KeyShortcuts.alias(action)))
        return item
    }
}
