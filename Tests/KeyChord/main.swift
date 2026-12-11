import Foundation

// A shortcut's key (iGhostVT/Application/KeyChord.swift): how it is stored,
// which keys a person may assign, and which shortcut gets a key two of them
// want.

var failures: [String] = []

func check<Value: Equatable>(_ actual: Value, _ expected: Value, _ description: String) {
    if actual == expected {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description): \(actual) != \(expected)")
        failures.append(description)
    }
}

typealias M = KeyChord.Modifiers

print("key-chord: stored form")
check(KeyChord("t", [.command, .shift]).stored, "shift+cmd+t", "modifiers lead the key in one order")
check(KeyChord(stored: "cmd+shift+t"), KeyChord("t", [.command, .shift]), "any order of modifiers reads back")
check(KeyChord(stored: "ctrl+alt+shift+cmd+\\"), KeyChord("\\", M.all), "all four modifiers")
check(KeyChord(stored: "cmd++"), KeyChord("+", .command), "a plus is a key too")
check(KeyChord(stored: "cmd+"), nil, "a modifier with no key is nothing")
check(KeyChord(stored: "cmd+tab"), KeyChord("tab", .command), "a key that is no character goes by its name")
check(KeyChord(stored: "alt+cmd+left"), KeyChord("left", [.option, .command]), "an arrow")
check(KeyChord(stored: "f5"), KeyChord("f5", []), "a function key alone")
check(KeyChord(stored: "cmd+enter"), nil, "a name nobody gave a key is nothing")
check(KeyChord(stored: "cmd+f13"), nil, "nor a function key past the twelfth")
check(KeyChord(stored: ""), nil, "empty is nothing")
check(KeyChord(stored: "t"), KeyChord("t", []), "a bare key reads, and is refused later")
for chord in [
    KeyChord("t", .command), KeyChord("=", [.command, .shift]), KeyChord("9", [.control, .option, .command]),
    KeyChord("up", [.shift, .command]), KeyChord("f12", .control), KeyChord("space", .option),
] {
    check(KeyChord(stored: chord.stored), chord, "\(chord.stored) survives a round trip")
}

print("key-chord: one spelling per key")
check(KeyChord("+", .command).normalized, KeyChord("=", [.command, .shift]), "a shifted glyph is its key with Shift")
check(KeyChord("T", [.command, .shift]).normalized, KeyChord("t", [.command, .shift]), "letters compare lowercased")
check(KeyChord("|", [.command, .shift]).normalized, KeyChord("\\", [.command, .shift]), "Shift is not counted twice")
check(KeyChord.unshiftedKey("?"), "/", "a press spelled with its shifted glyph matches")
check(KeyChord.unshiftedKey("Q"), "q", "a press spelled with a capital matches")
check(KeyChord("f5", .shift).normalized, KeyChord("f5", .shift), "a named key is its own spelling")

print("key-chord: display")
check(KeyChord("t", [.command, .shift]).display, "⇧⌘T", "modifiers in the menu's order")
check(KeyChord("s", [.control, .command]).display, "⌃⌘S", "Control leads")
check(KeyChord("tab", .control).display, "⌃⇥", "Tab has a glyph")
check(KeyChord("left", [.option, .command]).display, "⌥⌘←", "so has an arrow")
check(KeyChord("delete", .command).display, "⌘⌫", "and Delete")
check(KeyChord("f5", []).display, "F5", "a function key reads as it is engraved")
check(KeyChord("+", .command).display, "⌘+", "a default shows as it was written")

print("key-chord: what a person may assign")
check(KeyChord("y", .command).rejection, nil, "⌘ and a letter")
check(KeyChord("=", [.command, .shift]).rejection, nil, "⌘ and punctuation")
check(KeyChord("7", [.command, .option]).rejection, nil, "⌘ and a digit")
check(KeyChord("ü", .command).rejection, nil, "a letter of another layout")
check(KeyChord("t", [.control, .shift]).rejection, nil, "⌃ will do")
check(KeyChord("f", .option).rejection, nil, "so will ⌥")
check(KeyChord("t", []).rejection, .needsModifier, "a bare letter is typing")
check(KeyChord("t", .shift).rejection, .needsModifier, "and so is a capital")
check(KeyChord("space", .shift).rejection, .needsModifier, "Space types too")
check(KeyChord("space", .control).rejection, nil, "⌃Space")
check(KeyChord("left", .command).rejection, nil, "⌘ and an arrow")
check(KeyChord("left", .shift).rejection, nil, "⇧ and an arrow")
check(KeyChord("left", []).rejection, .needsModifier, "a bare arrow moves the cursor")
check(KeyChord("return", []).rejection, .needsModifier, "a bare Return")
check(KeyChord("return", .command).rejection, nil, "⌘ and Return")
check(KeyChord("delete", .option).rejection, nil, "⌥ and Delete")
check(KeyChord("f5", []).rejection, nil, "a function key needs nothing")
check(KeyChord("f5", .shift).rejection, nil, "nor minds Shift")
for (label, modifiers) in [
    ("bare", M()), ("shift", M.shift), ("ctrl", M.control),
    ("option", M.option), ("cmd", M.command), ("all modifiers", M.all),
] {
    check(KeyChord("\u{1B}", modifiers).rejection, .unsupportedKey, "Escape (\(label))")
}
check(KeyChord.namedKeys["escape"], nil, "escape is not a bindable named key")
check(KeyChord(stored: "cmd+escape"), nil, "stored cmd+escape is rejected")
check(KeyChord("\u{F704}", .command).rejection, .unsupportedKey, "a key AppKit spells in its private range")
check(KeyChord("UIKeyInputUpArrow", .command).rejection, .unsupportedKey, "a key spelled UIKit's way is no name")
check(KeyChord("f13", .command).rejection, .unsupportedKey, "a function key past the twelfth")

print("key-chord: who gets a key")
let entries = [
    KeyBindingEntry(id: "newTab", isAlias: false, defaultChord: KeyChord("t", .command)),
    KeyBindingEntry(id: "newTab", isAlias: true, defaultChord: KeyChord("n", .command)),
    KeyBindingEntry(id: "closeTab", isAlias: false, defaultChord: KeyChord("w", .command)),
    KeyBindingEntry(id: "bigger", isAlias: false, defaultChord: KeyChord("+", .command)),
    KeyBindingEntry(id: "bigger", isAlias: true, defaultChord: KeyChord("=", .command)),
    KeyBindingEntry(id: "find", isAlias: false, defaultChord: KeyChord("f", .command)),
]

func resolve(off: Set<String> = [], custom: [String: KeyChord] = [:]) -> [String?] {
    KeyBindingTable.resolve(entries, isEnabled: { !off.contains($0) }, customChord: { custom[$0] }).map { $0?.stored }
}

check(
    resolve(),
    ["cmd+t", "cmd+n", "cmd+w", "cmd++", "cmd+=", "cmd+f"],
    "with nothing changed every entry has its default",
)
check(
    resolve(off: ["newTab"]),
    [nil, nil, "cmd+w", "cmd++", "cmd+=", "cmd+f"],
    "a shortcut that is off gives up its key and its alias's",
)
check(
    resolve(custom: ["newTab": KeyChord("y", .command)]),
    ["cmd+y", "cmd+n", "cmd+w", "cmd++", "cmd+=", "cmd+f"],
    "an assigned key replaces the default and leaves the alias",
)
check(
    resolve(custom: ["closeTab": KeyChord("n", .command)]),
    ["cmd+t", nil, "cmd+n", "cmd++", "cmd+=", "cmd+f"],
    "an alias yields the key a listed shortcut was given",
)
check(
    resolve(custom: ["find": KeyChord("w", .command)]),
    ["cmd+t", "cmd+n", nil, "cmd++", "cmd+=", "cmd+w"],
    "an assigned key wins over another shortcut's default",
)
check(
    resolve(custom: ["newTab": KeyChord("y", .command), "closeTab": KeyChord("Y", .command)]),
    ["cmd+y", "cmd+n", nil, "cmd++", "cmd+=", "cmd+f"],
    "of two assigned the same key, the earlier keeps it",
)
check(
    resolve(custom: ["find": KeyChord("=", [.command, .shift])]),
    ["cmd+t", "cmd+n", "cmd+w", nil, "cmd+=", "shift+cmd+="],
    "⌘+ and ⇧⌘= are one key",
)
check(
    resolve(custom: ["find": KeyChord("f", .shift)]),
    ["cmd+t", "cmd+n", "cmd+w", "cmd++", "cmd+=", "cmd+f"],
    "a stored key a person could not have assigned is ignored",
)
check(
    resolve(custom: ["find": KeyChord("\u{1B}", .command)]),
    ["cmd+t", "cmd+n", "cmd+w", "cmd++", "cmd+=", "cmd+f"],
    "Escape cannot be bound as a shortcut chord",
)
check(
    resolve(custom: ["find": KeyChord("\u{1B}", [])]),
    ["cmd+t", "cmd+n", "cmd+w", "cmd++", "cmd+=", "cmd+f"],
    "bare Escape cannot be bound as a shortcut chord",
)
if let storedEscape = KeyChord(stored: "cmd+\u{1B}") {
    check(
        resolve(custom: ["find": storedEscape]),
        ["cmd+t", "cmd+n", "cmd+w", "cmd++", "cmd+=", "cmd+f"],
        "a stored Escape chord is never bound when resolving shortcuts",
    )
}
check(
    resolve(off: ["find"], custom: ["find": KeyChord("w", .command)]),
    ["cmd+t", "cmd+n", "cmd+w", "cmd++", "cmd+=", nil],
    "an assigned key takes nothing while its shortcut is off",
)

print("key-chord: who holds a key")
let defaults = KeyBindingTable.resolve(entries, isEnabled: { _ in true }, customChord: { _ in nil })

func holder(_ chord: KeyChord, excluding id: String) -> String? {
    KeyBindingTable.holder(of: chord, excluding: id, entries: entries, resolved: defaults).map { entries[$0].id }
}

check(holder(KeyChord("w", .command), excluding: "newTab"), "closeTab", "another shortcut's key is named")
check(holder(KeyChord("W", .command), excluding: "newTab"), "closeTab", "whatever its spelling")
check(holder(KeyChord("t", .command), excluding: "newTab"), nil, "a shortcut's own key is free to it")
check(holder(KeyChord("n", .command), excluding: "closeTab"), nil, "an alias holds nothing")
check(holder(KeyChord("=", [.command, .shift]), excluding: "find"), "bigger", "a shifted default is found by its key")
check(holder(KeyChord("y", .command), excluding: "find"), nil, "a free key has no holder")

if failures.isEmpty {
    print("key-chord: all passed")
} else {
    print("key-chord: \(failures.count) failed")
    exit(1)
}
