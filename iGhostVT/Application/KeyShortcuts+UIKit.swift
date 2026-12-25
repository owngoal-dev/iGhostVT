//
//  KeyShortcuts+UIKit.swift
//  iGhostVT
//

import UIKit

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

    init(keyCommandInput: String, _ modifiers: Modifiers) {
        self.init(Self.namesOfKeyCommandInputs[keyCommandInput] ?? keyCommandInput, modifiers)
    }

    var keyCommandInput: String {
        Self.keyCommandInputs[input] ?? input
    }
}

extension KeyShortcuts {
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

    /// Matches unshifted characters, modifier-ignored characters, and HID key fallback (for non-US layouts).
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
