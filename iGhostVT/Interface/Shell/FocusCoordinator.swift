//
//  FocusCoordinator.swift
//  iGhostVT
//

import GameController
import UIKit

/// The only place that hands the keyboard to a terminal, or takes it from one, after the terminal is on screen.
/// Whenever it may not, it leaves the first responder alone: whoever holds the keyboard then has a reason to.
@MainActor
final class FocusCoordinator {
    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let isKeyboardUp: () -> Bool
    /// Settings or the tab overview is over the terminals, or on its way there.
    let isCovered: () -> Bool

    /// Whether the terminal gets the keyboard once an alert, Settings or another app is out of the way. Nil while nothing
    /// has taken it. A window that has not been in front yet is to come up with the keyboard.
    private var isOwedKeyboard: Bool? = true

    init(
        tabManager: TabManager,
        interface: WindowInterfaceState,
        isKeyboardUp: @escaping () -> Bool,
        isCovered: @escaping () -> Bool,
    ) {
        self.tabManager = tabManager
        self.interface = interface
        self.isKeyboardUp = isKeyboardUp
        self.isCovered = isCovered
    }

    private var focusableTab: TerminalTab? {
        guard !isCovered(),
              let tab = tabManager.activeTab,
              !tab.isLocked,
              !tab.search.isEditing,
              !tab.isCoveredByStatusAlert,
              !hasOpenQuestion
        else { return nil }
        return tab
    }

    /// An alert is up, or the next one is about to be.
    private var hasOpenQuestion: Bool {
        tabManager.closeRequest != nil || !tabManager.clipboardRequests.isEmpty
            || interface.window.map(AlertViewController.isShowing(in:)) == true
    }

    /// Gives the active terminal the keyboard. On iOS this raises the software keyboard.
    func restore() {
        focusableTab?.focusTerminal()
    }

    /// A switch of tabs keeps the software keyboard as it was, up or down.
    func restoreAfterTabSwitch(keyboardWasVisible: Bool) {
        guard !isCovered() else { return }
        if let tab = tabManager.activeTab, keyboardWasVisible || tab.isKeyboardLocked {
            restore()
        }
        // A terminal behind would go on taking what a hardware keyboard types.
        let active = tabManager.activeTabID
        for tab in tabManager.tabs where tab.id != active && tab.hasTerminalFocus {
            _ = tab.terminalView?.resignFirstResponder()
        }
    }

    /// Only for the active tab: one behind must not move the focus when its shell ends.
    func statusDidChange(_ status: TerminalSessionStore.Status) {
        if case .failed = status {
            restore()
        } else {
            restoreAfterTabSwitch(keyboardWasVisible: isKeyboardUp())
        }
    }

    /// The active terminal, with the keyboard by the time this returns, so that the key asking for it is not lost.
    func focusForKeyPress() -> UIResponder? {
        guard let tab = focusableTab, tab.focusTerminal() else { return nil }
        return tab.terminalView
    }

    // MARK: - Interruptions

    /// Before an alert or Settings comes up, or the window leaves the front. Of several in a row the first one counts:
    /// by the next the terminal has lost the keyboard already.
    func keyboardWillBeTaken() {
        guard isOwedKeyboard == nil else { return }
        guard let tab = tabManager.activeTab, tab.hasTerminalFocus || tab.search.isEditing else {
            isOwedKeyboard = false
            return
        }
        // From iOS 27 the keys can be put away with the terminal still focused; focusing it again would raise them.
        guard #available(iOS 27.0, *) else {
            isOwedKeyboard = true
            return
        }
        isOwedKeyboard = isKeyboardUp() || tab.isKeyboardLocked || GCKeyboard.coalesced != nil
    }

    /// Something that took the keyboard is gone, or the window has come to the front. A keyboard that was down before
    /// stays down.
    func keyboardMayReturn() {
        guard let isOwed = isOwedKeyboard, !isCovered(), !hasOpenQuestion else { return }
        isOwedKeyboard = nil
        if isOwed {
            restore()
        }
    }

    /// The tab overview keeps its own note of the keyboard.
    func overviewDidClose() {
        isOwedKeyboard = nil
        restoreAfterTabSwitch(keyboardWasVisible: interface.keyboardVisibleBeforeSwitcher)
    }

    /// The software keyboard as a switch of tabs should find it, whatever covers the terminals just now.
    var keyboardBeforeTabSwitch: Bool {
        interface.showsSwitcher
            ? interface.keyboardVisibleBeforeSwitcher
            : isOwedKeyboard ?? isKeyboardUp()
    }
}
