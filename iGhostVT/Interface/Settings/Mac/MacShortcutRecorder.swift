//
//  MacShortcutRecorder.swift
//  iGhostVT
//

import SwiftUI

#if targetEnvironment(macCatalyst)

    /// Takes the key presses of the window that was key when it started,
    /// ahead of the menu bar, and lets none of them through. A press for
    /// another window ends it and goes on its way.
    @MainActor
    enum MacKeyDownMonitor {
        struct Press {
            let keyCode: Int
            /// A name in `KeyChord.namedKeys`, or the characters.
            let key: String
            let modifiers: KeyChord.Modifiers
        }

        private static var monitor: AnyObject?
        private static var onPress: ((Press) -> Bool)?
        private static var onLeave: (() -> Void)?
        private static weak var window: NSObject?
        private static var startedInWindow = false
        private static let keyDown = 10
        static let namedKeys: [Int: String] = [
            126: "up", 125: "down", 123: "left", 124: "right",
            36: "return", 76: "return", 48: "tab", 49: "space", 51: "delete",
            115: "home", 119: "end", 116: "pageup", 121: "pagedown",
            122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6",
            98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12",
        ]

        /// `onPress` answers false when nobody is left to take the press.
        static func start(onPress: @escaping (Press) -> Bool, onLeave: @escaping () -> Void) {
            self.onPress = onPress
            self.onLeave = onLeave
            window = keyWindow
            startedInWindow = window != nil
            let selector = NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")
            guard monitor == nil,
                  let eventClass = NSClassFromString("NSEvent"),
                  let method = class_getClassMethod(eventClass, selector)
            else { return }
            typealias Handler = @convention(block) (NSObject) -> NSObject?
            typealias AddMonitor = @convention(c) (AnyClass, Selector, UInt64, Handler) -> AnyObject?
            let block: Handler = { event in
                MainActor.assumeIsolated { take(event) } ? nil : event
            }
            monitor = unsafeBitCast(method_getImplementation(method), to: AddMonitor.self)(
                eventClass,
                selector,
                1 << keyDown,
                block,
            )
        }

        static func stop() {
            onPress = nil
            onLeave = nil
            guard let monitor, let eventClass = NSClassFromString("NSEvent") as? NSObject.Type else { return }
            _ = eventClass.perform(NSSelectorFromString("removeMonitor:"), with: monitor)
            self.monitor = nil
        }

        private static var keyWindow: NSObject? {
            guard let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
                  let app = appClass.perform(NSSelectorFromString("sharedApplication"))?
                  .takeUnretainedValue() as? NSObject
            else { return nil }
            return app.value(forKey: "keyWindow") as? NSObject
        }

        private static func isForItsWindow(_ event: NSObject) -> Bool {
            guard startedInWindow else { return true }
            guard let window else { return false }
            guard let target = event.value(forKey: "window") as? NSObject else { return true }
            return target === window
        }

        private static func take(_ event: NSObject) -> Bool {
            guard isForItsWindow(event), let keyCode = event.value(forKey: "keyCode") as? Int else {
                onLeave?()
                return false
            }
            // AppKit leaves Shift in: ⇧⌘= arrives as "+".
            let characters = event.value(forKey: "charactersIgnoringModifiers") as? String ?? ""
            let flags = event.value(forKey: "modifierFlags") as? Int ?? 0
            let modifiers = KeyChord.Modifiers(rawValue: flags).intersection(.all)
            guard let onPress, onPress(Press(keyCode: keyCode, key: namedKeys[keyCode] ?? characters, modifiers: modifiers)) else {
                stop()
                return false
            }
            return true
        }
    }

    /// The keys macOS answers itself.
    @MainActor
    enum MacSystemKeys {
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
        private static let handle = UnsafeMutableRawPointer(bitPattern: -2)
        private static let probeHotKeyID: UInt64 = 0x1_6947_5654
        private static let exclusiveHotKey: UInt32 = 1
        private static let hotKeyExists: Int32 = -9878

        static func hotKeys() -> Set<KeyChord> {
            typealias IsEnabled = @convention(c) (Int32) -> Bool
            typealias Value = @convention(c) (
                Int32,
                UnsafeMutablePointer<UInt16>,
                UnsafeMutablePointer<UInt16>,
                UnsafeMutablePointer<UInt32>,
            ) -> Int32
            guard let enabledSymbol = dlsym(handle, "CGSIsSymbolicHotKeyEnabled"),
                  let valueSymbol = dlsym(handle, "CGSGetSymbolicHotKeyValue")
            else { return [] }
            let isEnabled = unsafeBitCast(enabledSymbol, to: IsEnabled.self)
            let value = unsafeBitCast(valueSymbol, to: Value.self)
            var chords: Set<KeyChord> = []
            for hotKey in listedHotKeys.joined() where isEnabled(hotKey) {
                var character = noCharacter
                var keyCode: UInt16 = 0
                var flags: UInt32 = 0
                guard value(hotKey, &character, &keyCode, &flags) == 0 else { continue }
                let named = MacKeyDownMonitor.namedKeys[Int(keyCode)]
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
            typealias Target = @convention(c) () -> OpaquePointer?
            typealias Register = @convention(c) (
                UInt32,
                UInt32,
                UInt64,
                OpaquePointer?,
                UInt32,
                UnsafeMutablePointer<OpaquePointer?>,
            ) -> Int32
            typealias Unregister = @convention(c) (OpaquePointer?) -> Int32
            guard let targetSymbol = dlsym(handle, "GetApplicationEventTarget"),
                  let registerSymbol = dlsym(handle, "RegisterEventHotKey"),
                  let unregisterSymbol = dlsym(handle, "UnregisterEventHotKey")
            else { return [] }
            let target = unsafeBitCast(targetSymbol, to: Target.self)()
            let register = unsafeBitCast(registerSymbol, to: Register.self)
            let unregister = unsafeBitCast(unregisterSymbol, to: Unregister.self)
            let keyCodes = keyCodes()
            return chords.filter { chord in
                guard let keyCode = keyCodes[chord.input] else { return false }
                var hotKey: OpaquePointer?
                let status = register(
                    keyCode,
                    carbonModifiers(chord.modifiers),
                    probeHotKeyID,
                    target,
                    exclusiveHotKey,
                    &hotKey,
                )
                if let hotKey {
                    _ = unregister(hotKey)
                }
                return status == hotKeyExists
            }
        }

        private static func carbonModifiers(_ modifiers: KeyChord.Modifiers) -> UInt32 {
            var flags: UInt32 = 0
            if modifiers.contains(.command) { flags |= 1 << 8 }
            if modifiers.contains(.shift) { flags |= 1 << 9 }
            if modifiers.contains(.option) { flags |= 1 << 11 }
            if modifiers.contains(.control) { flags |= 1 << 12 }
            return flags
        }

        /// Each key's virtual key code under the current keyboard layout.
        private static func keyCodes() -> [String: UInt32] {
            typealias CopyLayout = @convention(c) () -> UnsafeMutableRawPointer?
            typealias Property = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer) -> UnsafeMutableRawPointer?
            typealias KeyboardType = @convention(c) () -> UInt8
            typealias Translate = @convention(c) (
                UnsafeRawPointer?,
                UInt16,
                UInt16,
                UInt32,
                UInt32,
                UInt32,
                UnsafeMutablePointer<UInt32>,
                Int,
                UnsafeMutablePointer<Int>,
                UnsafeMutablePointer<UInt16>,
            ) -> Int32
            var codes: [String: UInt32] = [:]
            for (keyCode, name) in MacKeyDownMonitor.namedKeys.sorted(by: { $0.key < $1.key }) where codes[name] == nil {
                codes[name] = UInt32(keyCode)
            }
            guard let copySymbol = dlsym(handle, "TISCopyCurrentASCIICapableKeyboardLayoutInputSource"),
                  let propertySymbol = dlsym(handle, "TISGetInputSourceProperty"),
                  let layoutKey = dlsym(handle, "kTISPropertyUnicodeKeyLayoutData")?.load(as: UnsafeRawPointer?.self),
                  let typeSymbol = dlsym(handle, "LMGetKbdType"),
                  let translateSymbol = dlsym(handle, "UCKeyTranslate"),
                  let source = unsafeBitCast(copySymbol, to: CopyLayout.self)()
            else { return codes }
            defer { Unmanaged<AnyObject>.fromOpaque(source).release() }
            guard let data = unsafeBitCast(propertySymbol, to: Property.self)(source, layoutKey) else { return codes }
            let layout = Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue() as Data
            let keyboardType = UInt32(unsafeBitCast(typeSymbol, to: KeyboardType.self)())
            let translate = unsafeBitCast(translateSymbol, to: Translate.self)
            let display: UInt16 = 3
            let noDeadKeys: UInt32 = 1
            layout.withUnsafeBytes { bytes in
                for keyCode in UInt16(0) ..< 127 where MacKeyDownMonitor.namedKeys[Int(keyCode)] == nil {
                    var deadKeys: UInt32 = 0
                    var length = 0
                    var characters = [UInt16](repeating: 0, count: 4)
                    let status = translate(
                        bytes.baseAddress,
                        keyCode,
                        display,
                        0,
                        keyboardType,
                        noDeadKeys,
                        &deadKeys,
                        characters.count,
                        &length,
                        &characters,
                    )
                    guard status == 0, length > 0 else { continue }
                    let key = String(utf16CodeUnits: characters, count: length).lowercased()
                    if codes[key] == nil {
                        codes[key] = UInt32(keyCode)
                    }
                }
            }
            return codes
        }
    }

    @MainActor
    final class MacShortcutsModel: ObservableObject {
        @Published private(set) var recording: KeyShortcut?
        @Published private(set) var notice: String?
        @Published private var systemHotKeys = MacSystemKeys.hotKeys()
        @Published private var chordsHeldElsewhere: Set<KeyChord> = []

        private var leavingObservers: [NSObjectProtocol] = []
        private static let escapeKeyCode = 53
        static let appBecameActive = Notification.Name("NSApplicationDidBecomeActiveNotification")
        private static let appResignedActive = Notification.Name("NSApplicationDidResignActiveNotification")
        private static let windowResignedKey = Notification.Name("NSWindowDidResignKeyNotification")

        func isRecording(_ shortcut: KeyShortcut) -> Bool {
            recording?.id == shortcut.id
        }

        func warning(for shortcut: KeyShortcut) -> String? {
            guard let chord = shortcut.chord?.normalized else { return nil }
            if systemHotKeys.contains(chord) {
                return Self.hotKeyNotice(chord)
            }
            return chordsHeldElsewhere.contains(chord) ? Self.heldElsewhereNotice(chord) : nil
        }

        func refreshTakenKeys() {
            guard recording == nil else { return }
            let hotKeys = MacSystemKeys.hotKeys()
            if hotKeys != systemHotKeys {
                systemHotKeys = hotKeys
            }
            let held = MacSystemKeys.chordsHeldElsewhere(
                among: Set(KeyShortcuts.all.compactMap { $0.chord?.normalized })
            )
            if held != chordsHeldElsewhere {
                chordsHeldElsewhere = held
            }
        }

        func toggle(_ shortcut: KeyShortcut) {
            stopRecording()
            let enables = !shortcut.isEnabled
            if enables, let holder = holder(of: shortcut.assignedChord, besides: shortcut) {
                notice = Self.heldNotice(shortcut.assignedChord, by: holder.title)
                return
            }
            objectWillChange.send()
            KeyShortcuts.setEnabled(enables, for: shortcut)
            notice = nil
        }

        func record(_ shortcut: KeyShortcut) {
            let wasRecordingIt = isRecording(shortcut)
            stopRecording()
            notice = nil
            guard !wasRecordingIt else { return }
            refreshTakenKeys()
            recording = shortcut
            MacKeyDownMonitor.start(
                onPress: { [weak self] press in
                    guard let self else { return false }
                    take(press, for: shortcut)
                    return true
                },
                onLeave: { [weak self] in self?.stopRecording() },
            )
            for name in [Self.windowResignedKey, Self.appResignedActive] {
                leavingObservers.append(NotificationCenter.default.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main,
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stopRecording() }
                })
            }
        }

        func restoreDefault(_ shortcut: KeyShortcut) {
            stopRecording()
            if shortcut.isEnabled, let holder = holder(of: shortcut.defaultChord, besides: shortcut) {
                notice = Self.heldNotice(shortcut.defaultChord, by: holder.title)
                return
            }
            objectWillChange.send()
            KeyShortcuts.setChord(nil, for: shortcut)
            notice = nil
        }

        func restoreDefaults() {
            stopRecording()
            objectWillChange.send()
            KeyShortcuts.restoreDefaults()
            notice = nil
        }

        func stopRecording() {
            guard recording != nil else { return }
            recording = nil
            MacKeyDownMonitor.stop()
            leavingObservers.forEach(NotificationCenter.default.removeObserver)
            leavingObservers = []
        }

        private func take(_ press: MacKeyDownMonitor.Press, for shortcut: KeyShortcut) {
            if press.keyCode == Self.escapeKeyCode, press.modifiers.isEmpty {
                stopRecording()
                notice = nil
                return
            }
            let chord = KeyChord(press.key, press.modifiers).normalized
            switch KeyShortcuts.problem(with: chord, for: shortcut) {
            case .rejected(.needsModifier):
                notice = String(localized: "Hold ⌘, ⌃ or ⌥ with that key.")
            case .rejected(.unsupportedKey):
                notice = String(localized: "That key cannot be a shortcut.")
            case let .heldByShortcut(holder):
                notice = Self.heldNotice(chord, by: holder.title)
            case let .heldByMenuItem(title) where !title.isEmpty:
                notice = Self.heldNotice(chord, by: title)
            case .heldByMenuItem:
                notice = Self.systemNotice(chord)
            case nil where MacSystemKeys.reserved.contains(chord):
                notice = Self.systemNotice(chord)
            case nil:
                objectWillChange.send()
                KeyShortcuts.setChord(chord, for: shortcut)
                KeyShortcuts.setEnabled(true, for: shortcut)
                stopRecording()
                refreshTakenKeys()
                notice = warning(for: shortcut)
            }
        }

        private func holder(of chord: KeyChord, besides shortcut: KeyShortcut) -> KeyShortcut? {
            if case let .heldByShortcut(holder) = KeyShortcuts.problem(with: chord, for: shortcut) {
                return holder
            }
            return nil
        }

        private static func hotKeyNotice(_ chord: KeyChord) -> String {
            String(localized: "macOS has taken \(chord.display) as a system shortcut.")
        }

        private static func heldElsewhereNotice(_ chord: KeyChord) -> String {
            String(localized: "Another app has taken \(chord.display) as a global shortcut.")
        }

        private static func systemNotice(_ chord: KeyChord) -> String {
            String(localized: "macOS uses \(chord.display) itself.")
        }

        private static func heldNotice(_ chord: KeyChord, by title: String) -> String {
            String(localized: "\(chord.display) is already the shortcut for “\(title)”.")
        }
    }

#endif
