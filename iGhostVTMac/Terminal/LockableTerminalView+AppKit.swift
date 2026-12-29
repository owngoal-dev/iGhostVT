//
//  LockableTerminalView+AppKit.swift
//  iGhostVT
//

import AppKit
import Combine
import CoreImage
import GhosttyKit
import GhosttyTerminal
import IOSurface

/// The terminal view with the tab's lock, the app's shortcuts, and what `AppTerminalView` does not do yet. Overrides
/// marked “library” go once libghostty-spm does the same.
final class LockableTerminalView: AppTerminalView, NSMenuItemValidation {
    /// Refuses the pointer and the keyboard while the session runs on.
    var isInteractionLocked = false {
        didSet {
            updateAccessibility()
            window?.invalidateCursorRects(for: self)
            guard isInteractionLocked, window?.firstResponder === self else { return }
            // Set while the tab's lock is still changing: whoever hears of the focus now would read the lock it had.
            DispatchQueue.main.async { [weak self] in
                guard let self, isInteractionLocked, window?.firstResponder === self else { return }
                window?.makeFirstResponder(nil)
            }
        }
    }

    /// For the shared code; a Mac has no keyboard to hide.
    var isSoftwareKeyboardLocked = false

    var uploadDroppedFiles: (@MainActor ([URL]) async -> [String?])?
    var onDroppedPaths: (@MainActor ([String]) -> Void)?
    var awaitConnection: (@MainActor () async -> Bool)?
    var terminalColumns: (@MainActor () -> Int?)?
    var onFind: (@MainActor (String?) -> Void)?
    var onLockedTouch: (() -> Void)?
    var onColorAppearanceChange: (() -> Void)?

    private var state: TerminalViewState? {
        delegate as? TerminalViewState
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        focusRingType = .none
        unregisterDraggedTypes()
        registerForDraggedTypes(TerminalDrop.types)
        updateAccessibility()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(mouseShapeChanged(_:)),
            name: TerminalViewState.mouseShapeDidChange,
            object: nil,
        )
        // Not under the view's own name: the library drops those whenever the view changes windows.
        windowChanges = NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)
            .sink { [weak self] notification in
                if let self, notification.object as? NSWindow === window {
                    pressedKeys = []
                }
            }
    }

    override func viewDidChangeEffectiveAppearance() {
        onColorAppearanceChange?()
        super.viewDidChangeEffectiveAppearance()
    }

    private func updateAccessibility() {
        setAccessibilityElement(!isInteractionLocked)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel(String(localized: "Terminal"))
    }

    // MARK: - Focus

    override var acceptsFirstResponder: Bool {
        !isInteractionLocked && super.acceptsFirstResponder
    }

    override func becomeFirstResponder() -> Bool {
        !isInteractionLocked && super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        let resigns = super.resignFirstResponder()
        if resigns {
            pressedKeys = []
        }
        return resigns
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isInteractionLocked ? nil : super.hitTest(point)
    }

    // MARK: - Keys

    /// Without the repeats and the release of a key that was pressed elsewhere: in another tab, in an alert.
    /// The release of one still down goes to whoever has the keyboard then.
    private var pressedKeys: Set<UInt16> = []
    private var windowChanges: AnyCancellable?
    private var isInKeyDown = false

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        if MainMenu.isKeyOfStandardItemThatIsOff(event) {
            // For the program in the terminal, then.
            if !super.performKeyEquivalent(with: event) {
                keyDown(with: event)
            }
            return true
        }
        return takeAppShortcut(event) || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // AppKit asks nobody about a key equivalent without ⌘ or ⌃. With ⇧ alone only a key like Return can be one.
        if !event.modifierFlags.isDisjoint(with: [.option, .function]) || KeyShortcuts.shortcut(for: event) != nil,
           takeAppShortcut(event)
        {
            return
        }
        guard !event.isARepeat || pressedKeys.contains(event.keyCode) else { return }
        pressedKeys.insert(event.keyCode)
        isInKeyDown = true
        defer { isInKeyDown = false }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        guard pressedKeys.remove(event.keyCode) != nil else { return }
        super.keyUp(with: event)
    }

    /// Ahead of the terminal, which has a use for almost every key. An open composition comes first.
    private func takeAppShortcut(_ event: NSEvent) -> Bool {
        !hasMarkedText() && MainMenu.perform(event)
    }

    /// Library: text from dictation, the emoji picker or a service is typed there as a paste, brackets and all. An open
    /// composition ahead of a key is committed as typing, and this key types nothing itself.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard !isInKeyDown, let text = (string as? NSAttributedString)?.string ?? string as? String, !text.isEmpty else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        setMarkedText(
            text,
            selectedRange: NSRange(location: text.utf16.count, length: 0),
            replacementRange: replacementRange,
        )
        sendKey(TerminalKeyPress(.sleep))
    }

    // MARK: - Mouse

    private var pressedButtons: Set<Int> = []
    private var isPointerInside = true

    private static let buttons: [Int: ghostty_input_mouse_button_e] = [
        2: GHOSTTY_MOUSE_MIDDLE, 3: GHOSTTY_MOUSE_EIGHT, 4: GHOSTTY_MOUSE_NINE, 5: GHOSTTY_MOUSE_SIX,
        6: GHOSTTY_MOUSE_SEVEN, 7: GHOSTTY_MOUSE_FOUR, 8: GHOSTTY_MOUSE_FIVE, 9: GHOSTTY_MOUSE_TEN,
        10: GHOSTTY_MOUSE_ELEVEN,
    ]

    /// Library: every other button is the middle one there, and that pastes. Here they are for programs that asked for
    /// the mouse.
    override func otherMouseDown(with event: NSEvent) {
        guard isMouseCaptured, Self.buttons[event.buttonNumber] != nil else { return }
        pressedButtons.insert(event.buttonNumber)
        sendButton(of: event, state: GHOSTTY_MOUSE_PRESS)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard pressedButtons.remove(event.buttonNumber) != nil else { return }
        sendButton(of: event, state: GHOSTTY_MOUSE_RELEASE)
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard pressedButtons.contains(event.buttonNumber) else { return }
        super.otherMouseDragged(with: event)
    }

    private func sendButton(of event: NSEvent, state: ghostty_input_mouse_state_e) {
        guard let button = Self.buttons[event.buttonNumber] else { return }
        let point = convert(event.locationInWindow, from: nil)
        let modifiers = TerminalInputModifiers(from: event.modifierFlags)
        sendMousePos(x: point.x, y: bounds.height - point.y, modifiers: modifiers)
        sendMouseButton(state: state, button: button, modifiers: modifiers)
    }

    /// The library hears of the pointer wherever it is over the view, also on top of the find field, the overview or
    /// an alert.
    override func mouseMoved(with event: NSEvent) {
        guard event.type == .mouseMoved else {
            super.mouseMoved(with: event)
            return
        }
        if isTopmost(under: event) {
            isPointerInside = true
            super.mouseMoved(with: event)
        } else if isPointerInside {
            isPointerInside = false
            mouseExited(with: event)
        }
    }

    private func isTopmost(under event: NSEvent) -> Bool {
        guard let content = window?.contentView else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        return content.hitTest(point) === self
    }

    // MARK: - Pointer shape

    private var pointer = NSCursor.iBeam

    /// Library: it reports the shape and shows none.
    override func resetCursorRects() {
        guard !isInteractionLocked else { return }
        addCursorRect(visibleRect, cursor: pointer)
    }

    @objc private func mouseShapeChanged(_ notification: Notification) {
        guard let state, notification.object as? TerminalViewState === state,
              let shape = notification.userInfo?[TerminalViewState.mouseShapeKey] as? TerminalMouseShape
        else { return }
        let cursor: NSCursor = shape == .text ? .iBeam : .arrow
        guard cursor !== pointer else { return }
        pointer = cursor
        window?.invalidateCursorRects(for: self)
    }

    // MARK: - Copy, paste, menu

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)): state?.surface?.hasSelection() == true
        case #selector(paste(_:)): TerminalDrop.canPaste(.general)
        default: true
        }
    }

    /// Library: Ghostty's own copy keeps the blanks that fill each line.
    override func copySelectedTextToPasteboard() -> Bool {
        guard let text = state?.surface?.readSelection(), !text.isEmpty else { return false }
        let region = selectionRegion
        let startColumn = region.map { $0.isRectangle || $0.isClippedAtTop ? 0 : $0.topLeft.column } ?? 0
        copyToPasteboard(TerminalCopyText.clean(text, startColumn: startColumn))
        return true
    }

    override func paste(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        if uploadDroppedFiles != nil, TerminalDrop.needsUpload(pasteboard) {
            AppLog.info(.drop, "paste on a remote tab: copying the pasteboard's files over")
            TerminalDrop.deliver(pasteboard, to: self)
        } else if TerminalDrop.hasText(pasteboard) {
            super.paste(sender)
        } else {
            TerminalDrop.deliver(pasteboard, to: self)
        }
    }

    /// Library: any selection anywhere is offered Copy there, over the right click of a program that uses the mouse.
    /// `point` is the surface's, from the top.
    override func selectionMenuPoint(at point: CGPoint) -> CGPoint? {
        guard !isMouseCaptured, selectionContains(CGPoint(x: point.x, y: bounds.height - point.y)) else { return nil }
        return point
    }

    // MARK: - Drops

    private var dropOperation: NSDragOperation = []

    /// AppKit keeps clicks from a window under a sheet, but not drops.
    private var takesDrops: Bool {
        !isInteractionLocked && window?.attachedSheet == nil
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropOperation = takesDrops && TerminalDrop.canTake(sender.draggingPasteboard) ? .copy : []
        return dropOperation
    }

    override func draggingUpdated(_: any NSDraggingInfo) -> NSDragOperation {
        dropOperation
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard takesDrops else { return false }
        return TerminalDrop.deliver(sender.draggingPasteboard, to: self)
    }

    // MARK: - Picture

    private static let imageContext = CIContext(options: [.cacheIntermediates: false])

    /// The frame on screen, or nil, also before there is any text on it: a tab left right after it opened has its text
    /// later, and no other frame. `snapshotImage()` draws the view, which for a Metal layer is a blank picture.
    func picture() -> PlatformImage? {
        guard state?.isSurfaceVisible == true, !bounds.isEmpty, let contents = layer?.contents,
              CFGetTypeID(contents as CFTypeRef) == IOSurfaceGetTypeID()
        else { return nil }
        let surface = unsafeDowncast(contents as AnyObject, to: IOSurface.self)
        let cell = state?.surfaceSize
        guard !surface.isBlank(
            cellWidth: Int(cell?.cellWidthPixels ?? 0),
            cellHeight: Int(cell?.cellHeightPixels ?? 0),
        ) else { return nil }
        let frame = CIImage(ioSurface: surface)
        // Copied now: the terminal draws its next frame into the same surface.
        guard let space = frame.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let image = Self.imageContext.createCGImage(
                  frame,
                  from: frame.extent,
                  format: .BGRA8,
                  colorSpace: space,
                  deferred: false,
              )
        else { return nil }
        return NSImage(cgImage: image, size: bounds.size)
    }
}

extension TerminalViewState: @retroactive TerminalSurfaceMouseShapeDelegate {
    static let mouseShapeDidChange = Notification.Name("TerminalMouseShapeDidChange")
    static let mouseShapeKey = "shape"

    public func terminalDidChangeMouseShape(_ shape: TerminalMouseShape) {
        NotificationCenter.default.post(
            name: Self.mouseShapeDidChange,
            object: self,
            userInfo: [Self.mouseShapeKey: shape],
        )
    }
}
