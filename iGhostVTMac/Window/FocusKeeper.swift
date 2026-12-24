//
//  FocusKeeper.swift
//  iGhostVT
//

import AppKit

/// The only one who moves the keyboard in a terminal window: to the active tab's terminal whenever it may have it, and
/// away from every other terminal.
@MainActor
final class FocusKeeper {
    private let tabManager: TabManager
    private let interface: WindowInterfaceState

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
    }

    /// Call after whatever `focusableTab` reads has changed.
    func update() {
        guard let window = interface.window else { return }
        let tab = focusableTab
        // Ghostty draws a terminal that takes the focus as the one being typed in, in a window behind as well.
        if let tab, window.isKeyWindow {
            tab.focusTerminal()
        } else if let terminal = window.firstResponder as? LockableTerminalView, terminal !== tab?.terminalView {
            window.makeFirstResponder(nil)
        }
    }

    /// For a key nobody in the window wanted. The terminal it should go to, with the keyboard.
    func terminalForTyping() -> LockableTerminalView? {
        guard let tab = focusableTab, tab.focusTerminal() else { return nil }
        return tab.terminalView
    }

    /// Keys stay out of the terminal under `view` for as long as that is up.
    func giveKeyboard(to view: NSView) {
        interface.window?.makeFirstResponder(view)
    }

    private var focusableTab: TerminalTab? {
        guard let window = interface.window,
              !interface.isSwitcherShowing,
              !AlertViewController.isShowing(in: window),
              window.attachedSheet == nil,
              let tab = tabManager.activeTab,
              !tab.isLocked,
              !tab.search.isEditing,
              tabManager.closeRequest == nil,
              tabManager.clipboardRequests.isEmpty,
              !tab.isCoveredByStatusAlert
        else { return nil }
        return tab
    }
}
