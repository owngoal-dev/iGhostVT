//
//  KeyShortcuts+AppKit.swift
//  iGhostVT
//

import AppKit

extension KeyChord {
    private static let keyEquivalents: [String: String] = {
        func character(_ key: Int) -> String {
            String(UnicodeScalar(UInt16(key)).map(Character.init) ?? " ")
        }
        var keys = [
            "up": character(NSUpArrowFunctionKey), "down": character(NSDownArrowFunctionKey),
            "left": character(NSLeftArrowFunctionKey), "right": character(NSRightArrowFunctionKey),
            "return": "\r", "tab": "\t", "space": " ", "delete": character(NSBackspaceCharacter),
            "home": character(NSHomeFunctionKey), "end": character(NSEndFunctionKey),
            "pageup": character(NSPageUpFunctionKey), "pagedown": character(NSPageDownFunctionKey),
        ]
        for number in 1 ... 12 {
            keys["f\(number)"] = character(NSF1FunctionKey + number - 1)
        }
        return keys
    }()

    private static let namesOfKeyEquivalents = Dictionary(uniqueKeysWithValues: keyEquivalents.map { ($1, $0) })

    init(keyEquivalent: String, _ flags: NSEvent.ModifierFlags) {
        self.init(
            Self.namesOfKeyEquivalents[keyEquivalent] ?? keyEquivalent,
            Modifiers(rawValue: Int(flags.rawValue)),
        )
    }

    var keyEquivalent: String {
        Self.keyEquivalents[input] ?? input
    }

    var modifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(modifiers.rawValue))
    }
}

extension KeyShortcuts {
    private static let keyNames: [UInt16: String] = [
        126: "up", 125: "down", 123: "left", 124: "right", 36: "return", 76: "return", 48: "tab", 49: "space",
        51: "delete", 115: "home", 119: "end", 116: "pageup", 121: "pagedown",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9", 109: "f10",
        103: "f11", 111: "f12",
        42: "\\", 33: "[", 30: "]", 24: "=", 27: "-", 43: ",", 47: ".", 41: ";", 39: "'", 44: "/", 50: "`",
    ]

    /// A French digit row types `&` for the 1 that ⌘1 means, and `&` read on a US layout is ⇧7.
    private static let digits: [UInt16: String] = [
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
    ]

    /// By what the key types, and by its place on a US layout for the layouts that type something else there.
    static func shortcut(for event: NSEvent) -> KeyShortcut? {
        let modifiers = KeyChord.Modifiers(rawValue: Int(event.modifierFlags.rawValue)).intersection(.all)
        let name = keyNames[event.keyCode]
        var spellings: Set<String> = []
        if let name, KeyChord.namedKeys[name] != nil {
            spellings = [name]
        } else {
            guard !modifiers.isEmpty else { return nil }
            for text in [event.characters(byApplyingModifiers: []), event.charactersIgnoringModifiers] {
                guard let text, text.count == 1 else { continue }
                let key = KeyChord.unshiftedKey(text)
                if digits[event.keyCode] == nil || key == text.lowercased() {
                    spellings.insert(key)
                }
            }
            if let place = name ?? digits[event.keyCode] {
                spellings.insert(place)
            }
        }
        let holders = indexByChord
        return spellings.compactMap { holders[KeyChord($0, modifiers)] }.min().map { all[$0] }
    }
}
