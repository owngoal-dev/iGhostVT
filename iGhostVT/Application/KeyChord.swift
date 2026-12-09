//
//  KeyChord.swift
//  iGhostVT
//

import Foundation

struct KeyChord: Hashable {
    /// The raw values are UIKit's and AppKit's own modifier bits.
    struct Modifiers: OptionSet, Hashable {
        let rawValue: Int

        static let shift = Modifiers(rawValue: 1 << 17)
        static let control = Modifiers(rawValue: 1 << 18)
        static let option = Modifiers(rawValue: 1 << 19)
        static let command = Modifiers(rawValue: 1 << 20)
        static let all: Modifiers = [.shift, .control, .option, .command]
    }

    enum Rejection: Equatable {
        case needsModifier
        case unsupportedKey
    }

    /// One character, or a name in `namedKeys`.
    let input: String
    let modifiers: Modifiers

    /// The keys that are no character, each with the glyph a menu prints.
    static let namedKeys: [String: String] = {
        var keys = [
            "up": "↑", "down": "↓", "left": "←", "right": "→",
            "return": "↩", "tab": "⇥", "space": "␣", "delete": "⌫",
            "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟",
        ]
        for number in 1 ... 12 {
            keys["f\(number)"] = "F\(number)"
        }
        return keys
    }()

    private var isNamedKey: Bool {
        Self.namedKeys[input] != nil
    }

    private var isFunctionKey: Bool {
        isNamedKey && input.hasPrefix("f") && Int(input.dropFirst()) != nil
    }

    init(_ input: String, _ modifiers: Modifiers) {
        self.input = input
        self.modifiers = modifiers.intersection(.all)
    }

    // ponytail: the shifted glyphs of a US layout.
    private static let unshifted: [String: String] = [
        "+": "=", "_": "-", "|": "\\", "{": "[", "}": "]", "<": ",", ">": ".",
        "?": "/", ":": ";", "\"": "'", "~": "`",
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
    ]

    static func unshiftedKey(_ text: String) -> String {
        unshifted[text] ?? text.lowercased()
    }

    /// The unshifted key with Shift in the flags: `+` under ⌘ is ⇧⌘=.
    var normalized: KeyChord {
        if isNamedKey {
            return self
        }
        if let base = Self.unshifted[input] {
            return KeyChord(base, modifiers.union(.shift))
        }
        return KeyChord(input.lowercased(), modifiers)
    }

    var display: String {
        var text = ""
        if modifiers.contains(.control) {
            text += "⌃"
        }
        if modifiers.contains(.option) {
            text += "⌥"
        }
        if modifiers.contains(.shift) {
            text += "⇧"
        }
        if modifiers.contains(.command) {
            text += "⌘"
        }
        return text + (Self.namedKeys[input] ?? input.uppercased())
    }

    /// Why a person may not give this chord to a shortcut, if they may not:
    /// a key that types needs ⌘, ⌃ or ⌥, any other key but a function key
    /// needs some modifier.
    var rejection: Rejection? {
        if isFunctionKey {
            return nil
        }
        guard isNamedKey || isPrintableKey else { return .unsupportedKey }
        let typesText = !isNamedKey || input == "space"
        let enough: Modifiers = typesText ? [.command, .control, .option] : .all
        return modifiers.isDisjoint(with: enough) ? .needsModifier : nil
    }

    private var isPrintableKey: Bool {
        guard input.count == 1 else { return false }
        return input.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .privateUse, .surrogate, .unassigned,
                 .spaceSeparator, .lineSeparator, .paragraphSeparator:
                false
            default:
                true
            }
        }
    }

    // MARK: - Stored form

    private static let storedNames: [(name: String, modifier: Modifiers)] = [
        ("ctrl", .control), ("alt", .option), ("shift", .shift), ("cmd", .command),
    ]

    /// `shift+cmd+t`, `alt+cmd+left`.
    var stored: String {
        Self.storedNames
            .filter { modifiers.contains($0.modifier) }
            .map { $0.name + "+" }
            .joined() + input
    }

    init?(stored: String) {
        var rest = Substring(stored)
        var modifiers: Modifiers = []
        var stripped = true
        while stripped {
            stripped = false
            for (name, modifier) in Self.storedNames where rest.count > name.count + 1 && rest.hasPrefix(name + "+") {
                rest = rest.dropFirst(name.count + 1)
                modifiers.insert(modifier)
                stripped = true
            }
        }
        guard rest.count == 1 || Self.namedKeys[String(rest)] != nil else { return nil }
        self.init(String(rest), modifiers)
    }
}

struct KeyBindingEntry {
    let id: String
    /// A second key of a listed shortcut: it keeps its key only while no
    /// listed shortcut holds it.
    let isAlias: Bool
    let defaultChord: KeyChord
}

enum KeyBindingTable {
    /// The key each entry answers to, `nil` for none. No two entries share
    /// one: a key a person assigned wins over a default, a default over an
    /// alias, and the earlier entry over a later one.
    static func resolve(
        _ entries: [KeyBindingEntry],
        isEnabled: (String) -> Bool,
        customChord: (String) -> KeyChord?,
    ) -> [KeyChord?] {
        var taken: Set<KeyChord> = []
        var resolved = [KeyChord?](repeating: nil, count: entries.count)

        func claim(_ index: Int, _ chord: KeyChord) {
            if taken.insert(chord.normalized).inserted {
                resolved[index] = chord
            }
        }

        var assigned: [Int: KeyChord] = [:]
        for (index, entry) in entries.enumerated() where !entry.isAlias && isEnabled(entry.id) {
            if let custom = customChord(entry.id), custom.rejection == nil {
                assigned[index] = custom
                claim(index, custom)
            }
        }
        for (index, entry) in entries.enumerated() where !entry.isAlias && isEnabled(entry.id) && assigned[index] == nil {
            claim(index, entry.defaultChord)
        }
        for (index, entry) in entries.enumerated() where entry.isAlias && isEnabled(entry.id) {
            claim(index, entry.defaultChord)
        }
        return resolved
    }

    /// The listed entry other than `id` that answers to `chord`.
    static func holder(
        of chord: KeyChord,
        excluding id: String,
        entries: [KeyBindingEntry],
        resolved: [KeyChord?],
    ) -> Int? {
        let wanted = chord.normalized
        return entries.indices.first { index in
            !entries[index].isAlias && entries[index].id != id && resolved[index]?.normalized == wanted
        }
    }
}
