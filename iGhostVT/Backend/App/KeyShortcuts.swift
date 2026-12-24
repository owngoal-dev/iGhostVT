//
//  KeyShortcuts.swift
//  iGhostVT
//

import Foundation

enum ShortcutGroup: CaseIterable {
    case tabs
    case interface
    case terminal

    var title: String {
        switch self {
        case .tabs: NSLocalizedString("Tabs", comment: "Settings: section of the tab and window shortcuts")
        case .interface: NSLocalizedString("Interface", comment: "Settings: section of the interface shortcuts")
        case .terminal: NSLocalizedString("Terminal", comment: "Settings: section of the terminal shortcuts")
        }
    }
}

/// One app shortcut shared by `AppMenus`, `LockableTerminalView` interception, and Settings.
struct KeyShortcut {
    let id: String
    let title: String
    let action: Selector
    let defaultChord: KeyChord
    let group: ShortcutGroup
    let propertyList: Int?
    let isHidden: Bool

    static func defaultsKey(for id: String) -> String {
        "Shortcut.\(id)"
    }

    static func chordDefaultsKey(for id: String) -> String {
        "Shortcut.\(id).key"
    }

    static func isEnabled(id: String) -> Bool {
        UserDefaults.standard.object(forKey: defaultsKey(for: id)) as? Bool ?? true
    }

    var defaultsKey: String {
        Self.defaultsKey(for: id)
    }

    var chordDefaultsKey: String {
        Self.chordDefaultsKey(for: id)
    }

    var isEnabled: Bool {
        Self.isEnabled(id: id)
    }

    @MainActor
    var chord: KeyChord? {
        KeyShortcuts.chord(for: self)
    }

    @MainActor
    var assignedChord: KeyChord {
        KeyShortcuts.customChord(for: id) ?? defaultChord
    }

    @MainActor
    var isCustomized: Bool {
        KeyShortcuts.customChord(for: id) != nil
    }

    @MainActor
    var display: String {
        assignedChord.display
    }
}

@MainActor
enum KeyShortcuts {
    static let numberedTabCount = 8
    /// The `propertyList` of the shortcut for the last tab.
    static let lastTabIndex = -1

    private typealias R = AppCommandResponder

    private static func L(_ key: String, _ comment: String) -> String {
        NSLocalizedString(key, comment: comment)
    }

    private static func listed(
        _ id: String,
        _ title: String,
        _ action: Selector,
        _ input: String,
        _ modifiers: KeyChord.Modifiers,
        _ group: ShortcutGroup,
        propertyList: Int? = nil,
    ) -> KeyShortcut {
        KeyShortcut(
            id: id,
            title: title,
            action: action,
            defaultChord: KeyChord(input, modifiers),
            group: group,
            propertyList: propertyList,
            isHidden: false,
        )
    }

    private static func alias(
        of id: String,
        _ action: Selector,
        _ input: String,
        _ modifiers: KeyChord.Modifiers,
        _ group: ShortcutGroup,
    ) -> KeyShortcut {
        KeyShortcut(
            id: id,
            title: "",
            action: action,
            defaultChord: KeyChord(input, modifiers),
            group: group,
            propertyList: nil,
            isHidden: true,
        )
    }

    static let all: [KeyShortcut] = {
        var list: [KeyShortcut] = [
            // Tabs and windows.
            listed(
                "newTab",
                L("New Tab", "Menu item: opens a new terminal tab"),
                #selector(R.newTab(_:)),
                "t",
                .command,
                .tabs,
            ),
            alias(of: "newTab", #selector(R.newTab(_:)), "n", .command, .tabs),
            listed(
                "newWindow",
                L("New Window", "Menu item: opens a new window"),
                #selector(R.newWindow(_:)),
                "n",
                [.command, .shift],
                .tabs,
            ),
            listed(
                "closeTab",
                L("Close Tab", "Menu item: closes the active terminal tab"),
                #selector(R.closeTab(_:)),
                "w",
                .command,
                .tabs,
            ),
            listed(
                "closeWindow",
                L("Close Window", "Menu item: closes the window"),
                #selector(R.closeWindow(_:)),
                "w",
                [.command, .shift],
                .tabs,
            ),
            listed(
                "previousTab",
                L("Show Previous Tab", "Menu item: activates the tab before the current one"),
                #selector(R.showPreviousTab(_:)),
                "tab",
                [.control, .shift],
                .tabs,
            ),
            alias(of: "previousTab", #selector(R.showPreviousTab(_:)), "[", [.command, .shift], .tabs),
            listed(
                "nextTab",
                L("Show Next Tab", "Menu item: activates the tab after the current one"),
                #selector(R.showNextTab(_:)),
                "tab",
                .control,
                .tabs,
            ),
            alias(of: "nextTab", #selector(R.showNextTab(_:)), "]", [.command, .shift], .tabs),
        ]
        for number in 1 ... numberedTabCount {
            list.append(listed(
                "selectTab.\(number)",
                String.localizedStringWithFormat(
                    L("Tab %d", "Menu item: switches to the tab at this position; %d is the position"),
                    number,
                ),
                #selector(R.selectTab(_:)),
                String(number),
                .command,
                .tabs,
                propertyList: number - 1,
            ))
        }
        list += [
            listed(
                "selectTab.last",
                L("Last Tab", "Menu item: switches to the last tab"),
                #selector(R.selectTab(_:)),
                "9",
                .command,
                .tabs,
                propertyList: lastTabIndex,
            ),
            // Interface.
            listed(
                "settings",
                L("Settings… (menu)", "Menu item: opens the app's settings; the English text is “Settings…”"),
                #selector(R.showSettings(_:)),
                ",",
                .command,
                .interface,
            ),
            listed(
                "sidebar",
                L("Show Sidebar", "Menu item: shows the tab sidebar"),
                #selector(R.toggleTabSidebar(_:)),
                "s",
                [.command, .control],
                .interface,
            ),
            alias(of: "sidebar", #selector(R.toggleTabSidebar(_:)), "l", [.command, .shift], .interface),
            listed(
                "switcher",
                L("Show All Tabs", "Menu item: opens the tab overview"),
                #selector(R.toggleTabSwitcher(_:)),
                "\\",
                [.command, .shift],
                .interface,
            ),
            listed(
                "exportText",
                L("Export Text…", "Menu item: shares the visible terminal text as a file"),
                #selector(R.exportTabText(_:)),
                "s",
                [.command, .shift],
                .interface,
            ),
            listed(
                "lockTab",
                L("Lock Tab", "Menu item: toggles the tab's input lock"),
                #selector(R.toggleTabLock(_:)),
                "l",
                [.command, .option],
                .interface,
            ),
        ]
        #if os(iOS) && !targetEnvironment(macCatalyst)
            list.append(listed(
                "lockKeyboard",
                L("Lock Keyboard", "Menu item: toggles the tab's keyboard lock"),
                #selector(R.toggleKeyboardLock(_:)),
                "k",
                [.command, .option],
                .interface,
            ))
        #endif
        list += [
            // Terminal.
            listed(
                "biggerText",
                L("Bigger", "Menu item: increases the terminal font size"),
                #selector(R.increaseFontSize(_:)),
                "+",
                .command,
                .terminal,
            ),
            alias(of: "biggerText", #selector(R.increaseFontSize(_:)), "=", .command, .terminal),
            listed(
                "smallerText",
                L("Smaller", "Menu item: decreases the terminal font size"),
                #selector(R.decreaseFontSize(_:)),
                "-",
                .command,
                .terminal,
            ),
            listed(
                "actualSize",
                L("Actual Size", "Menu item: resets the terminal font size"),
                #selector(R.resetFontSize(_:)),
                "0",
                .command,
                .terminal,
            ),
            listed(
                "clearScreen",
                L("Clear Screen", "Menu item: clears the terminal screen and scrollback"),
                #selector(R.clearScreen(_:)),
                "k",
                .command,
                .terminal,
            ),
            listed(
                "find",
                L("Find…", "Menu item: opens the find bar over the terminal"),
                #selector(R.findInTerminal(_:)),
                "f",
                .command,
                .terminal,
            ),
            listed(
                "findNext",
                L("Find Next", "Menu item: selects the next match, towards older output"),
                #selector(R.findNextMatch(_:)),
                "g",
                .command,
                .terminal,
            ),
            listed(
                "findPrevious",
                L("Find Previous", "Menu item: selects the previous match, towards newer output"),
                #selector(R.findPreviousMatch(_:)),
                "g",
                [.command, .shift],
                .terminal,
            ),
            listed(
                "findSelection",
                L("Use Selection for Find", "Menu item: searches the terminal for the selected text"),
                #selector(R.findSelection(_:)),
                "e",
                .command,
                .terminal,
            ),
        ]
        return list
    }()

    static func shortcut(_ action: Selector, propertyList: Int? = nil) -> KeyShortcut {
        all.first {
            $0.action == action && !$0.isHidden && $0.propertyList == propertyList
        }!
    }

    static func alias(_ action: Selector) -> KeyShortcut {
        all.first { $0.action == action && $0.isHidden }!
    }

    static func listed(in group: ShortcutGroup) -> [KeyShortcut] {
        let windowActions = [#selector(R.newWindow(_:)), #selector(R.closeWindow(_:))]
        let hasWindows = AppWindows.supportsMultipleWindows
        return all.filter { shortcut in
            shortcut.group == group
                && !shortcut.isHidden
                && (hasWindows || !windowActions.contains(shortcut.action))
        }
    }

    static func setEnabled(_ enabled: Bool, for shortcut: KeyShortcut) {
        UserDefaults.standard.set(enabled, forKey: shortcut.defaultsKey)
        keysDidChange()
    }

    // MARK: - Keys

    /// Populated by `AppMenus` whenever the menu bar rebuilds.
    static var systemChords: [KeyChord: String] = [:] {
        didSet { resolved = nil }
    }

    enum ChordProblem {
        case rejected(KeyChord.Rejection)
        case heldByShortcut(KeyShortcut)
        case heldByMenuItem(String)
    }

    private static let entries = all.map {
        KeyBindingEntry(id: $0.id, isAlias: $0.isHidden, defaultChord: $0.defaultChord)
    }

    private static var resolved: [KeyChord?]? {
        didSet { holders = nil }
    }

    private static var holders: [KeyChord: Int]?
    private static var defaultsObserver: NSObjectProtocol?

    private static var bindings: [KeyChord?] {
        if let resolved {
            return resolved
        }
        if defaultsObserver == nil {
            defaultsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: nil,
                queue: .main,
            ) { _ in
                MainActor.assumeIsolated { resolved = nil }
            }
        }
        let table = KeyBindingTable.resolve(
            entries,
            isEnabled: KeyShortcut.isEnabled(id:),
            customChord: customChord(for:),
        )
        resolved = table
        return table
    }

    static var indexByChord: [KeyChord: Int] {
        if let holders {
            return holders
        }
        var found: [KeyChord: Int] = [:]
        for (index, chord) in bindings.enumerated() {
            if let chord {
                found[chord.normalized] = index
            }
        }
        holders = found
        return found
    }

    private static func keysDidChange() {
        resolved = nil
        AppWindows.rebuildMenus()
    }

    static func customChord(for id: String) -> KeyChord? {
        #if os(macOS) || targetEnvironment(macCatalyst)
            guard let stored = UserDefaults.standard.string(forKey: KeyShortcut.chordDefaultsKey(for: id)),
                  let chord = KeyChord(stored: stored),
                  chord.rejection == nil,
                  systemChords[chord.normalized] == nil
            else { return nil }
            return chord
        #else
            return nil
        #endif
    }

    static func chord(for shortcut: KeyShortcut) -> KeyChord? {
        guard let index = all.firstIndex(where: {
            $0.id == shortcut.id && $0.isHidden == shortcut.isHidden && $0.defaultChord == shortcut.defaultChord
        }) else {
            return nil
        }
        return bindings[index]
    }

    static func problem(with chord: KeyChord, for shortcut: KeyShortcut) -> ChordProblem? {
        if let rejection = chord.rejection {
            return .rejected(rejection)
        }
        if let title = systemChords[chord.normalized] {
            return .heldByMenuItem(title)
        }
        if let holder = KeyBindingTable.holder(of: chord, excluding: shortcut.id, entries: entries, resolved: bindings) {
            return .heldByShortcut(all[holder])
        }
        return nil
    }

    static func setChord(_ chord: KeyChord?, for shortcut: KeyShortcut) {
        if let chord = chord?.normalized, chord != shortcut.defaultChord.normalized {
            UserDefaults.standard.set(chord.stored, forKey: shortcut.chordDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: shortcut.chordDefaultsKey)
        }
        keysDidChange()
    }

    static func restoreDefaults() {
        for shortcut in all where !shortcut.isHidden {
            UserDefaults.standard.removeObject(forKey: shortcut.chordDefaultsKey)
            UserDefaults.standard.removeObject(forKey: shortcut.defaultsKey)
        }
        keysDidChange()
    }
}
