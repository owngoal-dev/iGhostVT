//
//  TerminalWindow.swift
//  iGhostVT
//

import AppKit
import Combine

final class TerminalWindow: NSWindow {
    private static let preferredSize = NSSize(width: 908, height: 600)
    private static let minimumSize = NSSize(width: 477, height: 323)

    private let interface: WindowInterfaceState
    private let focus: FocusKeeper
    private var buttonMoves: [AnyCancellable] = []
    private var buttonsArePlacedSoon = false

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
        observeButtons()
    }

    // MARK: - Close, minimize, zoom

    private var windowButtons: [NSButton] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(standardWindowButton)
    }

    /// AppKit puts them back whenever it lays the title bar out, for a new title as well.
    private func observeButtons() {
        for button in windowButtons {
            button.postsFrameChangedNotifications = true
            buttonMoves.append(NotificationCenter.default
                .publisher(for: NSView.frameDidChangeNotification, object: button)
                .sink { [weak self] _ in self?.placeButtonsSoon() })
        }
    }

    /// AppKit ignores a move of the button it is just moving, so this waits for it to be done with all three. That is
    /// still ahead of the next drawing.
    private func placeButtonsSoon() {
        guard !buttonsArePlacedSoon else { return }
        buttonsArePlacedSoon = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                self?.placeButtons()
                // Only now: the moves just made are announced too.
                self?.buttonsArePlacedSoon = false
            }
        }
    }

    /// In the middle of the tab strip. A full-screen window has them in the menu bar's own band.
    func placeButtons() {
        guard !styleMask.contains(.fullScreen) else { return }
        for button in windowButtons {
            guard let bar = button.superview else { continue }
            let topInset = (TabStripView.height - button.frame.height) / 2
            let origin = NSPoint(
                x: button.frame.minX,
                y: bar.isFlipped ? topInset : bar.bounds.height - topInset - button.frame.height,
            )
            if button.frame.origin != origin {
                button.setFrameOrigin(origin)
            }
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
        } else if MainMenu.perform(event) {
            // A shortcut without ⌘ or ⌃: AppKit has not asked the menu bar about it.
            return
        } else if firstResponder === self, !event.modifierFlags.contains(.command),
                  let terminal = focus.terminalForTyping()
        {
            terminal.keyDown(with: event)
        } else {
            super.keyDown(with: event)
        }
    }
}
