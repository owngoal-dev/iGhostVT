//
//  SystemShortcuts.swift
//  iGhostVT
//

import AppKit
import Carbon.HIToolbox

/// The keys macOS, or another app, answers before this one sees them.
@MainActor
enum SystemShortcuts {
    /// The keys that are no character, by virtual key code, as `KeyChord` names them.
    static let namedKeys: [Int: String] = [
        126: "up", 125: "down", 123: "left", 124: "right",
        36: "return", 76: "return", 48: "tab", 49: "space", 51: "delete",
        115: "home", 119: "end", 116: "pageup", 121: "pagedown",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6",
        98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12",
    ]

    /// No menu the app can read lists these and no setting frees them:
    /// window cycling, the Apple menu's, and the alternates AppKit shows
    /// under Option (Quit and Keep Windows, Minimize All).
    static let reserved: Set<KeyChord> = [
        KeyChord("`", .command),
        KeyChord("`", [.command, .shift]),
        KeyChord("q", [.command, .shift]),
        KeyChord("q", [.command, .shift, .option]),
        KeyChord("q", [.command, .control]),
        KeyChord("q", [.command, .option]),
        KeyChord("m", [.command, .option]),
        KeyChord("space", [.command, .control]),
    ]

    /// Symbolic hot key ids of System Settings ▸ Keyboard ▸ Keyboard Shortcuts.
    private static let listedHotKeys: [ClosedRange<Int32>] = [
        7 ... 13, 15 ... 37, 52 ... 52, 57 ... 57, 59 ... 61, 64 ... 65,
        79 ... 82, 118 ... 133, 160 ... 163, 175 ... 175, 184 ... 185,
    ]

    private static let digitKeys: [Int: String] = [
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
    ]

    private static let typingKeys: Set<String> = ["return", "tab", "space", "delete"]
    private static let globe: UInt32 = 1 << 23
    private static let noCharacter: UInt16 = 0xFFFF

    /// Those switched on in System Settings.
    static func hotKeys() -> Set<KeyChord> {
        typealias IsEnabled = @convention(c) (Int32) -> Bool
        typealias Value = @convention(c) (
            Int32,
            UnsafeMutablePointer<UInt16>,
            UnsafeMutablePointer<UInt16>,
            UnsafeMutablePointer<UInt32>,
        ) -> Int32
        // In no header.
        let everyImage = UnsafeMutableRawPointer(bitPattern: -2)
        guard let enabledSymbol = dlsym(everyImage, "CGSIsSymbolicHotKeyEnabled"),
              let valueSymbol = dlsym(everyImage, "CGSGetSymbolicHotKeyValue")
        else { return [] }
        let isEnabled = unsafeBitCast(enabledSymbol, to: IsEnabled.self)
        let value = unsafeBitCast(valueSymbol, to: Value.self)
        var chords: Set<KeyChord> = []
        for hotKey in listedHotKeys.joined() where isEnabled(hotKey) {
            var character = noCharacter
            var keyCode: UInt16 = 0
            var flags: UInt32 = 0
            guard value(hotKey, &character, &keyCode, &flags) == 0 else { continue }
            let named = namedKeys[Int(keyCode)]
            let typed = digitKeys[Int(keyCode)]
                ?? (character == noCharacter ? nil : UnicodeScalar(character).map { String(Character($0)) })
            let needsGlobe = flags & globe != 0 && named.map(typingKeys.contains) != false
            guard !needsGlobe, let key = named ?? typed else { continue }
            chords.insert(KeyChord(key, KeyChord.Modifiers(rawValue: Int(flags))).normalized)
        }
        return chords
    }

    /// Those of `chords` another process holds as an exclusive global hot
    /// key: registering one exclusively fails for as long as it does.
    static func chordsHeldElsewhere(among chords: Set<KeyChord>) -> Set<KeyChord> {
        let keyCodes = keyCodes()
        return chords.filter { chord in
            guard let keyCode = keyCodes[chord.input] else { return false }
            var hotKey: EventHotKeyRef?
            let status = RegisterEventHotKey(
                keyCode,
                carbonModifiers(chord.modifiers),
                EventHotKeyID(signature: 0x6947_5654, id: 1),
                GetApplicationEventTarget(),
                OptionBits(kEventHotKeyExclusive),
                &hotKey,
            )
            if let hotKey {
                UnregisterEventHotKey(hotKey)
            }
            return status == OSStatus(eventHotKeyExistsErr)
        }
    }

    private static func carbonModifiers(_ modifiers: KeyChord.Modifiers) -> UInt32 {
        var flags = 0
        if modifiers.contains(.command) {
            flags |= cmdKey
        }
        if modifiers.contains(.shift) {
            flags |= shiftKey
        }
        if modifiers.contains(.option) {
            flags |= optionKey
        }
        if modifiers.contains(.control) {
            flags |= controlKey
        }
        return UInt32(flags)
    }

    /// Each key's virtual key code under the current keyboard layout.
    private static func keyCodes() -> [String: UInt32] {
        var codes: [String: UInt32] = [:]
        for (keyCode, name) in namedKeys.sorted(by: { $0.key < $1.key }) where codes[name] == nil {
            codes[name] = UInt32(keyCode)
        }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return codes }
        let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        layout.withUnsafeBytes { bytes in
            for keyCode in UInt16(0) ..< 127 where namedKeys[Int(keyCode)] == nil {
                var deadKeys: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress,
                    keyCode,
                    UInt16(kUCKeyActionDisplay),
                    0,
                    UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysMask),
                    &deadKeys,
                    characters.count,
                    &length,
                    &characters,
                )
                guard status == noErr, length > 0 else { continue }
                let key = String(utf16CodeUnits: characters, count: length).lowercased()
                if codes[key] == nil {
                    codes[key] = UInt32(keyCode)
                }
            }
        }
        return codes
    }
}
