//
//  ShortcutRecorder.swift
//  iGhostVT
//

import AppKit
import Combine

/// Changes the app's shortcuts: takes the next key pressed for one, and turns down a key that is spoken for.
@MainActor
final class ShortcutRecorder {
    private(set) var recording: KeyShortcut?
    /// Why the last key was turned down, or what stands in the way of the one just chosen.
    private(set) var notice: String?
    var onChange: () -> Void = {}

    private var systemHotKeys = SystemShortcuts.hotKeys()
    private var chordsHeldElsewhere: Set<KeyChord> = []
    private var monitor: Any?
    /// The window that was key when recording began.
    private weak var window: NSWindow?
    private var leaving: AnyCancellable?
    private static let escapeKeyCode: UInt16 = 53

    func isRecording(_ shortcut: KeyShortcut) -> Bool {
        recording?.id == shortcut.id
    }

    func warning(for shortcut: KeyShortcut) -> String? {
        guard let chord = shortcut.chord?.normalized else { return nil }
        if systemHotKeys.contains(chord) {
            return String(localized: "macOS has taken \(chord.display) as a system shortcut.")
        }
        return chordsHeldElsewhere.contains(chord)
            ? String(localized: "Another app has taken \(chord.display) as a global shortcut.")
            : nil
    }

    func refreshTakenKeys() {
        guard recording == nil else { return }
        systemHotKeys = SystemShortcuts.hotKeys()
        chordsHeldElsewhere = SystemShortcuts.chordsHeldElsewhere(
            among: Set(KeyShortcuts.all.compactMap { $0.chord?.normalized }),
        )
        onChange()
    }

    // MARK: - Changing

    func toggle(_ shortcut: KeyShortcut) {
        stopRecording()
        let enables = !shortcut.isEnabled
        if enables, let holder = holder(of: shortcut.assignedChord, besides: shortcut) {
            notice = Self.heldNotice(shortcut.assignedChord, by: holder.title)
        } else {
            KeyShortcuts.setEnabled(enables, for: shortcut)
            notice = nil
        }
        onChange()
    }

    func restoreDefault(_ shortcut: KeyShortcut) {
        stopRecording()
        if shortcut.isEnabled, let holder = holder(of: shortcut.defaultChord, besides: shortcut) {
            notice = Self.heldNotice(shortcut.defaultChord, by: holder.title)
        } else {
            KeyShortcuts.setChord(nil, for: shortcut)
            notice = nil
        }
        onChange()
    }

    func restoreDefaults() {
        stopRecording()
        KeyShortcuts.restoreDefaults()
        notice = nil
        onChange()
    }

    private func holder(of chord: KeyChord, besides shortcut: KeyShortcut) -> KeyShortcut? {
        if case let .heldByShortcut(holder) = KeyShortcuts.problem(with: chord, for: shortcut) {
            return holder
        }
        return nil
    }

    // MARK: - Recording

    /// Pressed again, it stops.
    func record(_ shortcut: KeyShortcut) {
        let wasRecordingIt = isRecording(shortcut)
        stopRecording()
        notice = nil
        guard !wasRecordingIt else { return onChange() }
        refreshTakenKeys()
        recording = shortcut
        window = NSApp.keyWindow
        // Ahead of the menu bar, and nothing pressed reaches it.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.take(event, for: shortcut) == true ? nil : event
        }
        let center = NotificationCenter.default
        leaving = center.publisher(for: NSWindow.didResignKeyNotification)
            .merge(with: center.publisher(for: NSApplication.didResignActiveNotification))
            .sink { [weak self] _ in self?.stopRecording() }
        onChange()
    }

    func stopRecording() {
        guard recording != nil else { return }
        recording = nil
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        leaving = nil
        onChange()
    }

    /// Whether the press ends here. One meant for another window ends the recording and goes on its way.
    private func take(_ event: NSEvent, for shortcut: KeyShortcut) -> Bool {
        guard let window, event.window == nil || event.window === window else {
            stopRecording()
            return false
        }
        let modifiers = KeyChord.Modifiers(rawValue: Int(event.modifierFlags.rawValue)).intersection(.all)
        if event.keyCode == Self.escapeKeyCode, modifiers.isEmpty {
            notice = nil
            stopRecording()
            return true
        }
        // AppKit leaves Shift in: ⇧⌘= arrives as "+".
        let key = SystemShortcuts.namedKeys[Int(event.keyCode)] ?? event.charactersIgnoringModifiers ?? ""
        take(KeyChord(key, modifiers).normalized, for: shortcut)
        return true
    }

    private func take(_ chord: KeyChord, for shortcut: KeyShortcut) {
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
        case nil where SystemShortcuts.reserved.contains(chord):
            notice = Self.systemNotice(chord)
        case nil:
            KeyShortcuts.setChord(chord, for: shortcut)
            KeyShortcuts.setEnabled(true, for: shortcut)
            stopRecording()
            refreshTakenKeys()
            notice = warning(for: shortcut)
        }
        onChange()
    }

    private static func systemNotice(_ chord: KeyChord) -> String {
        String(localized: "macOS uses \(chord.display) itself.")
    }

    private static func heldNotice(_ chord: KeyChord, by title: String) -> String {
        String(localized: "\(chord.display) is already the shortcut for “\(title)”.")
    }
}
