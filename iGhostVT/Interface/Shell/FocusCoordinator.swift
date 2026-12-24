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
    private let isKeyboardVisible: () -> Bool
    private let isCovered: () -> Bool

    /// Whether the terminal is owed the keyboard once the alert on screen is gone. Nil while there is no alert.
    private(set) var isOwedFocusAfterAlert: Bool?

    /// `isCovered`: Settings or the tab overview is over the terminals, or on its way there.
    init(
        tabManager: TabManager,
        interface: WindowInterfaceState,
        isKeyboardVisible: @escaping () -> Bool,
        isCovered: @escaping () -> Bool,
    ) {
        self.tabManager = tabManager
        self.interface = interface
        self.isKeyboardVisible = isKeyboardVisible
        self.isCovered = isCovered
    }

    private var focusableTab: TerminalTab? {
        guard !isCovered(),
              let tab = tabManager.activeTab,
              !tab.isLocked,
              !tab.search.isEditing,
              tabManager.closeRequest == nil,
              tabManager.clipboardRequests.isEmpty,
              !tab.isCoveredByStatusAlert,
              interface.window.map(AlertViewController.isShowing(in:)) != true
        else { return nil }
        return tab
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
            restoreAfterTabSwitch(keyboardWasVisible: isKeyboardVisible())
        }
    }

    /// The active terminal, with the keyboard by the time this returns, so that the key asking for it is not lost.
    func focusForKeyPress() -> UIResponder? {
        guard let tab = focusableTab, tab.focusTerminal() else { return nil }
        return tab.terminalView
    }

    // MARK: - Alerts

    /// Before the alert takes the keyboard. One that takes another's place changes nothing.
    func alertWillShow() {
        guard isOwedFocusAfterAlert == nil else { return }
        guard let tab = tabManager.activeTab, tab.hasTerminalFocus else {
            isOwedFocusAfterAlert = false
            return
        }
        // From iOS 27 the keys can be put away with the terminal still focused; focusing it again would raise them.
        isOwedFocusAfterAlert = isKeyboardVisible() || tab.isKeyboardLocked || GCKeyboard.coalesced != nil
    }

    /// The last alert is gone: the keyboard is as it was before the first.
    func alertsDidClose() {
        guard let isOwed = isOwedFocusAfterAlert else { return }
        isOwedFocusAfterAlert = nil
        if isOwed {
            restore()
        }
    }
}
