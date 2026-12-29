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

    private var isSceneActive: Bool {
        interface.window?.windowScene?.activationState == .foregroundActive
    }

    private var anotherSceneHoldsTerminalFocus: Bool {
        LockableTerminalView.hasActiveResponder(inSceneOtherThan: interface.window?.windowScene)
    }

    private var focusableTab: TerminalTab? {
        guard isSceneActive,
              !isCovered(),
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
            || interface.window.map(SystemAlert.isShowing(in:)) == true
    }

    /// Gives the active terminal the keyboard. On iOS this raises the software keyboard.
    /// Programmatic callers leave `allowStealingActiveScene` false so background/side-by-side status changes
    /// do not yank focus away from another foreground-active window where the user is typing.
    func restore(allowStealingActiveScene: Bool = false) {
        guard allowStealingActiveScene || !anotherSceneHoldsTerminalFocus else { return }
        focusableTab?.focusTerminal()
    }

    /// A switch of tabs keeps the keyboard as it was: `passesFocus` is what `passesFocusOnTabSwitch` said before it.
    func restoreAfterTabSwitch(passesFocus: Bool, allowStealingActiveScene: Bool = false) {
        guard !isCovered() else { return }
        if let tab = tabManager.activeTab, passesFocus || tab.isKeyboardLocked {
            restore(allowStealingActiveScene: allowStealingActiveScene)
        }
        // A terminal behind would go on taking what a hardware keyboard types.
        let active = tabManager.activeTabID
        for tab in tabManager.tabs where tab.id != active && tab.hasTerminalFocus {
            _ = tab.terminalView?.resignFirstResponder()
        }
    }

    /// Only for the active tab: one behind must not move the focus when its shell ends.
    func statusDidChange(_ status: TerminalSessionStore.Status) {
        guard !anotherSceneHoldsTerminalFocus else { return }
        if case .failed = status {
            restore()
        } else {
            restoreAfterTabSwitch(passesFocus: isKeyboardUp())
        }
    }

    /// The active terminal, with the keyboard by the time this returns, so that the key asking for it is not lost.
    func focusForKeyPress() -> UIResponder? {
        guard let tab = focusableTab, tab.focusTerminal() else { return nil }
        return tab.terminalView
    }

    // MARK: - The Keyboard as It Was

    /// Whether focusing a terminal leaves the software keyboard as it is: up already, or not needed. From iOS 27 the keys
    /// can be put away with the terminal still focused, and focusing one raises them again.
    private var focusLeavesKeysAlone: Bool {
        isKeyboardUp() || Self.hasHardwareKeyboard
    }

    /// A folded iPad folio counts as one too.
    private static var hasHardwareKeyboard: Bool {
        #if DEBUG
            // A simulator types as one does, and does not report it.
            if UserDefaults.standard.bool(forKey: "UITestHardwareKeyboard") {
                return true
            }
        #endif
        return GCKeyboard.coalesced != nil
    }

    /// Asked before a switch of tabs, whatever covers the terminals just then: whether the terminal coming forward gets
    /// the keyboard. A hardware keyboard goes on from one terminal to the next, and its key bar stays up.
    var passesFocusOnTabSwitch: Bool {
        if interface.showsSwitcher {
            return interface.keyboardVisibleBeforeSwitcher
        }
        return isOwedKeyboard ?? isKeyboardInUse
    }

    /// Closing a tab takes it from the list before its terminal leaves the window, so the window is asked.
    var isKeyboardInUse: Bool {
        isKeyboardUp() || interface.window?.firstResponderView is LockableTerminalView && focusLeavesKeysAlone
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
        guard #available(iOS 27.0, *) else {
            isOwedKeyboard = true
            return
        }
        isOwedKeyboard = focusLeavesKeysAlone || tab.isKeyboardLocked
    }

    /// Settings leaves the keyboard to a terminal that has it, and all that is typed would go there.
    /// UIKit gives the keyboard back as an alert starts to go, and runs what was answered only once it is gone. A terminal
    /// that lets go of it first gets nothing back: the keys would come up for a tab about to close, then for the next one.
    func willBeCovered() {
        keyboardWillBeTaken()
        resignTerminalIfFocused()
    }

    /// The scene left the foreground while another scene of this app remains in front: resign a focused
    /// terminal so a background scene does not hold onto first responder or selection display alongside it.
    func willLeaveFront() {
        let ownScene = interface.window?.windowScene
        let anotherSceneInFront = UIApplication.shared.connectedScenes.contains { scene in
            guard let windowScene = scene as? UIWindowScene,
                  windowScene.session.role == .windowApplication,
                  windowScene !== ownScene
            else { return false }
            return windowScene.activationState == .foregroundActive
                || windowScene.activationState == .foregroundInactive
        }
        guard anotherSceneInFront else { return }
        if !isCovered() {
            keyboardWillBeTaken()
        }
        resignTerminalIfFocused()
    }

    private func resignTerminalIfFocused() {
        if let terminal = interface.window?.firstResponderView as? LockableTerminalView {
            _ = terminal.resignFirstResponder()
        }
    }

    /// A tap on the terminal. What came over it since keeps the keyboard, and the terminal gets it afterwards.
    func mayToggleKeyboard() -> Bool {
        guard isCovered() || hasOpenQuestion else { return true }
        isOwedKeyboard = true
        return false
    }

    /// Something that took the keyboard is gone, or the window has come to the front. A keyboard that was down before
    /// stays down. Keep the debt if the scene is not active yet so `didActivateNotification` can restore it later.
    func keyboardMayReturn() {
        guard isSceneActive, let isOwed = isOwedKeyboard, !isCovered(), !hasOpenQuestion else { return }
        isOwedKeyboard = nil
        if isOwed {
            restore(allowStealingActiveScene: true)
        }
    }

    /// The tab overview keeps its own note of the keyboard.
    func overviewDidClose() {
        guard isSceneActive else {
            isOwedKeyboard = interface.keyboardVisibleBeforeSwitcher
            return
        }
        isOwedKeyboard = nil
        restoreAfterTabSwitch(
            passesFocus: interface.keyboardVisibleBeforeSwitcher,
            allowStealingActiveScene: true,
        )
    }
}
