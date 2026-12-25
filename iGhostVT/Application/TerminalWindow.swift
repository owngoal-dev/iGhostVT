//
//  TerminalWindow.swift
//  iGhostVT
//

import UIKit

/// Top-level window responder routing menu commands and unconsumed hardware typing to the active tab.
final class TerminalWindow: UIWindow, AppCommandResponder {
    let tabManager: TabManager
    let interface: WindowInterfaceState

    init(windowScene: UIWindowScene, tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        super.init(windowScene: windowScene)
        interface.window = self
        interface.tabManager = tabManager
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Typing Without Focus

    private var forwardedPresses: [UIPress: UIResponder] = [:]

    /// Captures unconsumed hardware typing when no focus-system item is focused so the first
    /// keystroke on an unfocused tab focuses and reaches the terminal instead of being dropped.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        #if !targetEnvironment(macCatalyst)
            heldClose.keyWentDown()
        #endif
        guard presses.allSatisfy(Self.isTypingPress),
              !isShowingModal,
              UIFocusSystem.focusSystem(for: self)?.focusedItem == nil,
              let terminal = interface.focusActiveTerminal?()
        else {
            super.pressesBegan(presses, with: event)
            return
        }
        for press in presses {
            forwardedPresses[press] = terminal
        }
        terminal.pressesBegan(presses, with: event)
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = forward(presses, ending: false) { $0.pressesChanged($1, with: event) }
        if !rest.isEmpty { super.pressesChanged(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = forward(presses, ending: true) { $0.pressesEnded($1, with: event) }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = forward(presses, ending: true) { $0.pressesCancelled($1, with: event) }
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }

    private func forward(
        _ presses: Set<UIPress>,
        ending: Bool,
        deliver: (UIResponder, Set<UIPress>) -> Void,
    ) -> Set<UIPress> {
        var rest = presses
        for press in presses {
            let terminal = ending ? forwardedPresses.removeValue(forKey: press) : forwardedPresses[press]
            guard let terminal else { continue }
            rest.remove(press)
            deliver(terminal, [press])
        }
        return rest
    }

    private static func isTypingPress(_ press: UIPress) -> Bool {
        guard let key = press.key else { return false }
        if key.modifierFlags.contains(.command) || KeyShortcuts.shortcut(for: key) != nil { return false }
        switch key.keyCode {
        case .keyboardLeftShift, .keyboardRightShift, .keyboardLeftControl, .keyboardRightControl,
             .keyboardLeftAlt, .keyboardRightAlt, .keyboardLeftGUI, .keyboardRightGUI,
             .keyboardCapsLock, .keyboardLANG1, .keyboardLANG2:
            return false
        default:
            return true
        }
    }

    // MARK: - Validation

    private var isShowingModal: Bool {
        rootViewController?.presentedViewController != nil
    }

    /// The page over all others, alerts included.
    private var topPage: UIViewController? {
        var top = rootViewController?.presentedViewController
        while let next = top?.presentedViewController {
            top = next
        }
        return top
    }

    private var activeTab: TerminalTab? {
        tabManager.activeTab
    }

    private var hasActiveTab: Bool {
        !isShowingModal && activeTab != nil
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(newTab(_:)), #selector(showSettings(_:)):
            return !isShowingModal
        case #selector(closeTab(_:)):
            #if targetEnvironment(macCatalyst)
                return !isShowingModal
            #else
                // Refused here, Command-W goes on to iPadOS, which closes the window with the page in it. An alert lets
                // no key through.
                return !(topPage is SystemAlert)
            #endif
        case #selector(toggleTabSwitcher(_:)):
            return !isShowingModal || interface.showsSwitcher
        case #selector(newWindow(_:)), #selector(closeWindow(_:)):
            return UIApplication.shared.supportsMultipleScenes
        case #selector(toggleTabSidebar(_:)):
            return !isShowingModal && traitCollection.horizontalSizeClass == .regular
        case #selector(selectTab(_:)):
            guard hasActiveTab, let index = Self.tabIndex(of: sender) else { return false }
            return tab(atCommandIndex: index) != nil
        case #selector(increaseFontSize(_:)):
            return hasActiveTab && activeTab?.fontSize.canStep(by: 1) == true
        case #selector(decreaseFontSize(_:)):
            return hasActiveTab && activeTab?.fontSize.canStep(by: -1) == true
        case #selector(resetFontSize(_:)):
            return hasActiveTab && activeTab?.attributes.fontOffset != 0
        case #selector(exportTabText(_:)),
             #selector(clearScreen(_:)),
             #selector(showNextTab(_:)),
             #selector(showPreviousTab(_:)),
             #selector(toggleTabLock(_:)):
            return hasActiveTab
        case #selector(findInTerminal(_:)),
             #selector(findNextMatch(_:)),
             #selector(findPreviousMatch(_:)),
             #selector(findSelection(_:)):
            return hasActiveTab && activeTab?.isCoveredByStatusAlert == false
        case #selector(toggleKeyboardLock(_:)):
            #if targetEnvironment(macCatalyst)
                return false
            #else
                return hasActiveTab
            #endif
        default:
            return super.canPerformAction(action, withSender: sender)
        }
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        switch command.action {
        case #selector(toggleTabSidebar(_:)):
            command.title = interface.showsSidebar
                ? NSLocalizedString("Hide Sidebar", comment: "Menu item: hides the tab sidebar")
                : NSLocalizedString("Show Sidebar", comment: "Menu item: shows the tab sidebar")
        case #selector(toggleTabSwitcher(_:)):
            command.title = interface.showsSwitcher
                ? NSLocalizedString("Exit Tab Overview", comment: "Menu item: closes the tab overview")
                : NSLocalizedString("Show All Tabs", comment: "Menu item: opens the tab overview")
        case #selector(closeTab(_:)):
            #if !targetEnvironment(macCatalyst)
                guard topPage == nil else {
                    command.title = String(localized: "Close")
                    break
                }
            #endif
            command.title = activeTab == nil
                ? NSLocalizedString("Close Window", comment: "Menu item: closes the window")
                : NSLocalizedString("Close Tab", comment: "Menu item: closes the active terminal tab")
        case #selector(toggleTabLock(_:)):
            command.state = activeTab?.isLocked == true ? .on : .off
        case #selector(toggleKeyboardLock(_:)):
            command.state = activeTab?.isKeyboardLocked == true ? .on : .off
        default:
            break
        }
    }

    private static func tabIndex(of sender: Any?) -> Int? {
        (sender as? UICommand)?.propertyList as? Int
    }

    private func tab(atCommandIndex index: Int) -> TerminalTab? {
        let tabs = tabManager.tabs
        if index == KeyShortcuts.lastTabIndex {
            return tabs.last
        }
        return tabs.indices.contains(index) ? tabs[index] : nil
    }

    // MARK: - File

    func newTab(_ sender: Any?) {
        if (sender as? UIKeyCommand)?.propertyList as? String == AppMenus.aliasPropertyList {
            _ = tabManager.newTab(.home)
        } else {
            _ = tabManager.newTab(besideActiveTab: true)
        }
    }

    func newWindow(_: Any?) {
        AppWindows.openWindow()
    }

    #if !targetEnvironment(macCatalyst)
        private var heldClose = HeldCommand()
    #endif

    func closeTab(_ sender: Any?) {
        #if !targetEnvironment(macCatalyst)
            // A terminal sends its own, once for a key, and keeps the key to itself.
            if sender is UIKeyCommand, heldClose.isRepeat(at: ProcessInfo.processInfo.systemUptime) {
                return
            }
            if let topPage {
                return close(topPage)
            }
        #endif
        guard let tab = activeTab else { return closeEmptyWindow() }
        tabManager.requestClose(tab, from: .keyCommand)
    }

    #if !targetEnvironment(macCatalyst)
        /// As a swipe down would, so not a page that has to be gone through. A question waits for its answer.
        private func close(_ page: UIViewController) {
            guard !(page is UIAlertController), !page.isModalInPresentation,
                  !page.isBeingPresented, !page.isBeingDismissed
            else { return }
            page.dismiss(animated: true)
        }
    #endif

    private func closeEmptyWindow() {
        #if targetEnvironment(macCatalyst)
            let hasOtherWindows = UIApplication.shared.connectedScenes.contains { scene in
                scene !== windowScene
                    && scene.activationState != .unattached
                    && !SettingsWindow.isSettings(scene.session)
            }
            if hasOtherWindows {
                closeWindow(nil)
            } else {
                AppTermination.terminate()
            }
        #else
            if UIApplication.shared.supportsMultipleScenes {
                closeWindow(nil)
            } else {
                _ = UIApplication.shared.perform(NSSelectorFromString("suspend"))
            }
        #endif
    }

    func closeWindow(_: Any?) {
        guard let session = windowScene?.session else { return }
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
    }

    func exportTabText(_: Any?) {
        guard let tab = activeTab else { return }
        TabPageExport.exportText(of: tab, in: self)
    }

    func showSettings(_: Any?) {
        interface.showsSettingsSheet = true
    }

    // MARK: - View

    func toggleTabSidebar(_: Any?) {
        interface.showsSidebar.toggle()
    }

    func toggleTabSwitcher(_: Any?) {
        interface.toggleSwitcher()
    }

    func increaseFontSize(_: Any?) {
        activeTab?.fontSize.step(by: 1)
    }

    func decreaseFontSize(_: Any?) {
        activeTab?.fontSize.step(by: -1)
    }

    func resetFontSize(_: Any?) {
        activeTab?.fontSize.reset()
    }

    func clearScreen(_: Any?) {
        _ = activeTab?.terminal.performBindingAction("clear_screen")
    }

    // MARK: - Find

    func findInTerminal(_: Any?) {
        activeTab?.search.present()
    }

    func findNextMatch(_: Any?) {
        activeTab?.search.navigate(.older)
    }

    func findPreviousMatch(_: Any?) {
        activeTab?.search.navigate(.newer)
    }

    func findSelection(_: Any?) {
        _ = activeTab?.terminal.performBindingAction("search_selection")
    }

    // MARK: - Window

    func showNextTab(_: Any?) {
        tabManager.activateAdjacentTab(offset: 1)
        handKeyboardOver()
    }

    func showPreviousTab(_: Any?) {
        tabManager.activateAdjacentTab(offset: -1)
        handKeyboardOver()
    }

    func selectTab(_ sender: Any?) {
        guard let index = Self.tabIndex(of: sender), let tab = tab(atCommandIndex: index) else { return }
        tabManager.activeTabID = tab.id
        handKeyboardOver()
    }

    /// The Mac's `RootView` does so a turn later, and a key typed right behind the command would go to the tab before.
    private func handKeyboardOver() {
        #if targetEnvironment(macCatalyst)
            _ = interface.focusActiveTerminal?()
        #endif
    }

    func toggleTabLock(_: Any?) {
        activeTab?.isLocked.toggle()
    }

    func toggleKeyboardLock(_: Any?) {
        activeTab?.isKeyboardLocked.toggle()
    }
}
