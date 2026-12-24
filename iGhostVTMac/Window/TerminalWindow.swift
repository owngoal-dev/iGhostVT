//
//  TerminalWindow.swift
//  iGhostVT
//

import AppKit

final class TerminalWindow: NSWindow {
    private static let preferredSize = NSSize(width: 908, height: 600)
    private static let minimumSize = NSSize(width: 477, height: 323)
    private static let buttonHeight: CGFloat = 16

    private let interface: WindowInterfaceState
    private let focus: FocusKeeper

    init(interface: WindowInterfaceState, focus: FocusKeeper) {
        self.interface = interface
        self.focus = focus
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.preferredSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false,
        )
        contentMinSize = Self.minimumSize
        collectionBehavior.insert(.fullScreenPrimary)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        titlebarSeparatorStyle = .none
        tabbingMode = .disallowed
        // The first window takes every session of the last run; another one brought back beside it would be empty.
        isRestorable = false
        isReleasedWhenClosed = false
        // Or a press on a tab, in the title bar's band, would move the window. The bare chrome moves it by itself.
        isMovable = false
        acceptsMouseMovedEvents = true
    }

    /// In the middle of the tab strip. AppKit puts them back whenever it lays the title bar out.
    func placeButtons() {
        let topInset = (TabStripView.height - Self.buttonHeight) / 2
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = standardWindowButton(kind), let bar = button.superview else { continue }
            let y = bar.isFlipped ? topInset : bar.bounds.height - topInset - button.frame.height
            button.setFrameOrigin(NSPoint(x: button.frame.minX, y: y))
        }
    }

    // MARK: - Keys

    /// Before AppKit tries the menu bar itself: that would let a command that is off just now fall through, to be typed.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        super.performKeyEquivalent(with: event) || MainMenu.perform(event)
    }

    /// Only what no view wanted gets here. Typing goes to the terminal, which takes the keyboard with it.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, interface.isSwitcherShowing {
            interface.closeSwitcher()
        } else if firstResponder === self, !event.modifierFlags.contains(.command),
                  let terminal = focus.terminalForTyping()
        {
            terminal.keyDown(with: event)
        } else {
            super.keyDown(with: event)
        }
    }
}
