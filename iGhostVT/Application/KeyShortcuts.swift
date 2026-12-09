//
//  KeyShortcuts.swift
//  iGhostVT
//

import UIKit

/// The sections Settings ▸ Keyboard ▸ Shortcuts lists the keys under.
/// Grouping only: every shortcut has its own switch.
enum ShortcutGroup: CaseIterable {
    /// Opening, closing, and switching tabs and windows.
    case tabs
    /// Settings, the sidebar, the switcher, export, the locks.
    case interface
    /// Font size, clear screen and find — ghostty's own actions, which the
    /// app fronts so the size preference follows and the find bar opens.
    case terminal

    var title: String {
        switch self {
        case .tabs: NSLocalizedString("Tabs", comment: "Settings: section of the tab and window shortcuts")
        case .interface: NSLocalizedString("Interface", comment: "Settings: section of the interface shortcuts")
        case .terminal: NSLocalizedString("Terminal", comment: "Settings: section of the terminal shortcuts")
        }
    }
}

/// One key the app claims: what it does, which chord, and where Settings
/// lists it. `KeyShortcuts.all` is the list; `AppMenus` turns each into
/// its menu element, and `LockableTerminalView` intercepts the chord before
/// the terminal can eat it — the library's `pressesBegan` swallows every
/// hardware key without calling `super`, so with a terminal focused UIKit
/// never reaches the menu's key commands on its own.
///
/// A shortcut the user switched off hands its key to the terminal like any
/// other key and loses the key beside its menu item. On the Mac a person
/// may give a listed shortcut another key (`KeyShortcuts.setChord`).
/// A hidden alias (⌘N for New Tab) follows the switch of its listed twin
/// and keeps its key while no listed shortcut has it.
struct KeyShortcut {
    /// The switch's name in UserDefaults; an alias carries its twin's.
    let id: String
    /// The menu item's title, localized. Aliases are never listed.
    let title: String
    let action: Selector
    let defaultChord: KeyChord
    let group: ShortcutGroup
    /// The tab index Go to Tab carries; `nil` for every other shortcut.
    let propertyList: Int?
    let isHidden: Bool

    var defaultsKey: String {
        "Shortcut.\(id)"
    }

    var chordDefaultsKey: String {
        "Shortcut.\(id).key"
    }

    var isEnabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    /// The key it answers to now: none while it is off, or while another
    /// shortcut has the key.
    @MainActor
    var chord: KeyChord? {
        KeyShortcuts.chord(for: self)
    }

    /// The key Settings shows beside it, on or off.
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

extension KeyChord.Modifiers {
    init(_ flags: UIKeyModifierFlags) {
        self = Self(rawValue: flags.rawValue).intersection(.all)
    }

    var keyModifierFlags: UIKeyModifierFlags {
        UIKeyModifierFlags(rawValue: rawValue)
    }
}

extension KeyChord {
    private static let keyCommandInputs: [String: String] = {
        var inputs = [
            "up": UIKeyCommand.inputUpArrow, "down": UIKeyCommand.inputDownArrow,
            "left": UIKeyCommand.inputLeftArrow, "right": UIKeyCommand.inputRightArrow,
            "return": "\r", "tab": "\t", "space": " ", "delete": UIKeyCommand.inputDelete,
            "home": UIKeyCommand.inputHome, "end": UIKeyCommand.inputEnd,
            "pageup": UIKeyCommand.inputPageUp, "pagedown": UIKeyCommand.inputPageDown,
        ]
        let functionKeys = [
            UIKeyCommand.f1, UIKeyCommand.f2, UIKeyCommand.f3, UIKeyCommand.f4,
            UIKeyCommand.f5, UIKeyCommand.f6, UIKeyCommand.f7, UIKeyCommand.f8,
            UIKeyCommand.f9, UIKeyCommand.f10, UIKeyCommand.f11, UIKeyCommand.f12,
        ]
        for (index, input) in functionKeys.enumerated() {
            inputs["f\(index + 1)"] = input
        }
        return inputs
    }()

    private static let namesOfKeyCommandInputs = Dictionary(uniqueKeysWithValues: keyCommandInputs.map { ($1, $0) })

    /// From a `UIKeyCommand`'s input, which spells an arrow or a function
    /// key in UIKit's own strings.
    init(keyCommandInput: String, _ modifiers: Modifiers) {
        self.init(Self.namesOfKeyCommandInputs[keyCommandInput] ?? keyCommandInput, modifiers)
    }

    var keyCommandInput: String {
        Self.keyCommandInputs[input] ?? input
    }
}

@MainActor
enum KeyShortcuts {
    /// How many tabs Go to Tab names by position (⌘1–⌘8); the ninth key is
    /// Last Tab. `AppMenus` builds its submenu from the same count.
    static let numberedTabCount = 8

    private typealias R = AppCommandResponder

    private static func L(_ key: String, _ comment: String) -> String {
        NSLocalizedString(key, comment: comment)
    }

    private static func listed(
        _ id: String,
        _ title: String,
        _ action: Selector,
        _ input: String,
        _ modifiers: UIKeyModifierFlags,
        _ group: ShortcutGroup,
        propertyList: Int? = nil,
    ) -> KeyShortcut {
        KeyShortcut(
            id: id,
            title: title,
            action: action,
            defaultChord: KeyChord(keyCommandInput: input, KeyChord.Modifiers(modifiers)),
            group: group,
            propertyList: propertyList,
            isHidden: false,
        )
    }

    private static func alias(
        of id: String,
        _ action: Selector,
        _ input: String,
        _ modifiers: UIKeyModifierFlags,
        _ group: ShortcutGroup,
    ) -> KeyShortcut {
        KeyShortcut(
            id: id,
            title: "",
            action: action,
            defaultChord: KeyChord(keyCommandInput: input, KeyChord.Modifiers(modifiers)),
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
                "\t",
                [.control, .shift],
                .tabs,
            ),
            alias(of: "previousTab", #selector(R.showPreviousTab(_:)), "[", [.command, .shift], .tabs),
            listed(
                "nextTab",
                L("Show Next Tab", "Menu item: activates the tab after the current one"),
                #selector(R.showNextTab(_:)),
                "\t",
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
                propertyList: AppMenus.lastTabIndex,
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
                [.command, .alternate],
                .interface,
            ),
        ]
        // The keyboard lock is not offered on the Mac (`TabContextMenu`
        // has the reasoning); neither is its key.
        #if !targetEnvironment(macCatalyst)
            list.append(listed(
                "lockKeyboard",
                L("Lock Keyboard", "Menu item: toggles the tab's keyboard lock"),
                #selector(R.toggleKeyboardLock(_:)),
                "k",
                [.command, .alternate],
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

    /// What Settings lists under a section: the listed shortcuts, in
    /// menu order. A phone runs one scene, so the window commands — always
    /// disabled there — are not offered as switches either.
    static func listed(in group: ShortcutGroup) -> [KeyShortcut] {
        let windowActions = [#selector(R.newWindow(_:)), #selector(R.closeWindow(_:))]
        let hasWindows = UIApplication.shared.supportsMultipleScenes
        return all.filter { shortcut in
            shortcut.group == group
                && !shortcut.isHidden
                && (hasWindows || !windowActions.contains(shortcut.action))
        }
    }

    /// Flips one switch and rebuilds the menu, so the menu bar and the
    /// hold-⌘ overlay stop (or resume) claiming the key at once.
    static func setEnabled(_ enabled: Bool, for shortcut: KeyShortcut) {
        UserDefaults.standard.set(enabled, forKey: shortcut.defaultsKey)
        keysDidChange()
    }

    // MARK: - Keys

    /// A person assigns keys on the Mac alone: an iPhone or iPad reads the
    /// defaults, whatever is stored.
    static var canRebind: Bool {
        #if targetEnvironment(macCatalyst)
            return true
        #else
            return false
        #endif
    }

    /// The keys the system's own menu items hold, each with its item's
    /// title. `AppMenus` fills it whenever the menu is built.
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
            isEnabled: { UserDefaults.standard.object(forKey: "Shortcut.\($0)") as? Bool ?? true },
            customChord: customChord(for:),
        )
        resolved = table
        return table
    }

    private static var indexByChord: [KeyChord: Int] {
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
        UIMenuSystem.main.setNeedsRebuild()
    }

    static func customChord(for id: String) -> KeyChord? {
        guard canRebind,
              let stored = UserDefaults.standard.string(forKey: "Shortcut.\(id).key"),
              let chord = KeyChord(stored: stored),
              chord.rejection == nil,
              systemChords[chord.normalized] == nil
        else { return nil }
        return chord
    }

    static func chord(for shortcut: KeyShortcut) -> KeyChord? {
        guard let index = all.firstIndex(where: {
            $0.id == shortcut.id && $0.isHidden == shortcut.isHidden && $0.defaultChord == shortcut.defaultChord
        }) else {
            return nil
        }
        return bindings[index]
    }

    /// Why `shortcut` may not have `chord`: not a key a person may assign,
    /// or one a menu item of the system's or another shortcut answers to.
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

    /// `nil` puts the default back. The caller has asked `problem` first.
    static func setChord(_ chord: KeyChord?, for shortcut: KeyShortcut) {
        if let chord = chord?.normalized, chord != shortcut.defaultChord.normalized {
            UserDefaults.standard.set(chord.stored, forKey: shortcut.chordDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: shortcut.chordDefaultsKey)
        }
        keysDidChange()
    }

    /// Every shortcut on, with the key it shipped with.
    static func restoreDefaults() {
        for shortcut in all where !shortcut.isHidden {
            UserDefaults.standard.removeObject(forKey: shortcut.chordDefaultsKey)
            UserDefaults.standard.removeObject(forKey: shortcut.defaultsKey)
        }
        keysDidChange()
    }

    // MARK: - Matching a press

    // A press also offers the key's HID name, which is what a non-US
    // layout falls back on.
    private static let hidNames: [UIKeyboardHIDUsage: String] = [
        .keyboardBackslash: "\\", .keyboardOpenBracket: "[", .keyboardCloseBracket: "]",
        .keyboardEqualSign: "=", .keyboardHyphen: "-", .keyboardComma: ",", .keyboardPeriod: ".",
        .keyboardSemicolon: ";", .keyboardQuote: "'", .keyboardSlash: "/", .keyboardGraveAccentAndTilde: "`",
        .keyboardTab: "tab", .keyboardReturnOrEnter: "return", .keypadEnter: "return", .keyboardSpacebar: "space",
        .keyboardDeleteOrBackspace: "delete",
        .keyboardUpArrow: "up", .keyboardDownArrow: "down", .keyboardLeftArrow: "left", .keyboardRightArrow: "right",
        .keyboardHome: "home", .keyboardEnd: "end", .keyboardPageUp: "pageup", .keyboardPageDown: "pagedown",
        .keyboardF1: "f1", .keyboardF2: "f2", .keyboardF3: "f3", .keyboardF4: "f4",
        .keyboardF5: "f5", .keyboardF6: "f6", .keyboardF7: "f7", .keyboardF8: "f8",
        .keyboardF9: "f9", .keyboardF10: "f10", .keyboardF11: "f11", .keyboardF12: "f12",
    ]

    /// The enabled shortcut this press is, if it is one. A key that is no
    /// character goes by its HID name. Any other is compared unshifted
    /// with Shift in the flags, on every spelling a press carries: the
    /// characters, the characters ignoring modifiers, and the key's HID
    /// name, so ⇧⌘\ matches whether the press says "|" or "\".
    static func shortcut(for key: UIKey) -> KeyShortcut? {
        let modifiers = KeyChord.Modifiers(key.modifierFlags)
        let name = hidNames[key.keyCode]
        var spellings: Set<String> = []
        if let name, KeyChord.namedKeys[name] != nil {
            spellings = [name]
        } else {
            guard !modifiers.isEmpty else { return nil }
            for text in [key.characters, key.charactersIgnoringModifiers] where text.count == 1 {
                spellings.insert(KeyChord.unshiftedKey(text))
            }
            if let name {
                spellings.insert(name)
            }
        }
        let holders = indexByChord
        return spellings.compactMap { holders[KeyChord($0, modifiers)] }.min().map { all[$0] }
    }
}
