//
//  TerminalWindow.swift
//  iGhostVT
//

import Combine
import UIKit

/// Per-window UI presentations and sidebar state shared between menu commands and SwiftUI.
@MainActor
final class WindowInterfaceState: ObservableObject {
    @Published private(set) var showsSwitcher = false
    @Published var showsSettingsSheet = false
    @Published var sidebar = SidebarState()

    var showsSidebar: Bool {
        get { sidebar.showsSidebar }
        set {
            guard sidebar.showsSidebar != newValue else { return }
            sidebar.showsSidebar = newValue
        }
    }

    var sidebarWidth: Double {
        get { sidebar.sidebarWidth }
        set {
            let clamped = SidebarState.clampWidth(newValue)
            guard sidebar.sidebarWidth != clamped else { return }
            sidebar.sidebarWidth = clamped
        }
    }

    var collapsedDevices: Set<String> {
        sidebar.collapsedDevices
    }

    func isDeviceCollapsed(_ key: String) -> Bool {
        sidebar.isDeviceCollapsed(key)
    }

    func toggleDeviceCollapsed(_ key: String) {
        sidebar.toggleDeviceCollapsed(key)
    }

    func expandDevice(_ key: String) {
        guard sidebar.isDeviceCollapsed(key) else { return }
        sidebar.expandDevice(key)
    }

    let didBecomeKey = PassthroughSubject<Void, Never>()
    /// Cleared in `SceneDelegate.sceneDidDisconnect` to break the `RootView` retain cycle.
    var focusActiveTerminal: (() -> UIResponder?)?
    var willShowSwitcher: (() -> Void)?
    var didHideSwitcher: (() -> Void)?
    /// Noted before the overview takes the keyboard from the terminal, so closing it knows whether to raise it again.
    var keyboardVisibleBeforeSwitcher = false

    weak var window: UIWindow?
    weak var tabManager: TabManager?

    @MainActor
    func showRemoteAccess() {
        SettingsSheet.remoteAccessRequest.send(true)
        showsSettingsSheet = true
    }

    // MARK: - The tab overview

    private var switcherPanel: TabSwitcherPanel?
    private var switcherAttempt: DispatchWorkItem?
    private static let switcherPresentLimit: TimeInterval = 2

    var isSwitcherShowing: Bool {
        showsSwitcher || switcherPanel != nil
    }

    /// Presents directly via UIKit rather than SwiftUI's `fullScreenCover` so rejected
    /// presentations (e.g. while a menu dismisses) can retry without leaving stale binding state.
    func openSwitcher() {
        guard switcherPanel == nil else { return }
        guard let window, let host = window.rootViewController, let tabManager else { return }
        let panel = TabSwitcherPanel(tabManager: tabManager) { [weak self] in
            self?.closeSwitcher()
        }
        panel.onAppear = { [weak self] in
            self?.showsSwitcher = true
        }
        panel.onDisappear = { [weak self] in
            self?.switcherDidDisappear()
        }
        switcherPanel = panel
        willShowSwitcher?()
        presentSwitcher(panel, on: host, until: CFAbsoluteTimeGetCurrent() + Self.switcherPresentLimit)
    }

    func toggleSwitcher() {
        if switcherPanel != nil {
            closeSwitcher()
        } else {
            openSwitcher()
        }
    }

    /// `action` runs once no overview is left over the tabs: a field behind one cannot keep the keyboard.
    func closeSwitcher(then action: (() -> Void)? = nil) {
        switcherAttempt?.cancel()
        switcherAttempt = nil
        guard let panel = switcherPanel, panel.presentingViewController != nil else {
            switcherPanel = nil
            action?()
            return
        }
        guard !panel.isBeingDismissed else { return }
        panel.dismiss(animated: true, completion: action)
    }

    private func switcherDidDisappear() {
        switcherAttempt?.cancel()
        switcherAttempt = nil
        switcherPanel = nil
        showsSwitcher = false
        didHideSwitcher?()
    }

    private func presentSwitcher(
        _ panel: TabSwitcherPanel,
        on host: UIViewController,
        until deadline: CFAbsoluteTime,
    ) {
        guard switcherPanel === panel, panel.presentingViewController == nil else { return }
        guard CFAbsoluteTimeGetCurrent() < deadline else {
            AppLog.warning(.tabs, "the tab overview was not presented: the window stayed busy")
            switcherPanel = nil
            return
        }
        if host.presentedViewController == nil {
            host.present(panel, animated: true)
        }
        guard panel.presentingViewController == nil else { return }
        let attempt = DispatchWorkItem { [weak self, weak panel] in
            guard let self, let panel else { return }
            presentSwitcher(panel, on: host, until: deadline)
        }
        switcherAttempt?.cancel()
        switcherAttempt = attempt
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: attempt)
    }
}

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

    static func requestNewWindow() {
        guard UIApplication.shared.supportsMultipleScenes else { return }
        UIApplication.shared.requestSceneSessionActivation(
            nil,
            userActivity: nil,
            options: nil,
            errorHandler: nil,
        )
    }

    /// Makes an open window the current one.
    static func bringForward(_ scene: UIWindowScene) {
        UIApplication.shared.requestSceneSessionActivation(
            scene.session,
            userActivity: nil,
            options: forwardOptions(for: scene),
            errorHandler: nil,
        )
    }

    /// iPadOS 26 takes the current window off the screen when it, or nobody, is named as asking for another. A window
    /// already on screen asks for itself, and both stay.
    private static func forwardOptions(for scene: UIWindowScene) -> UIScene.ActivationRequestOptions? {
        #if targetEnvironment(macCatalyst)
            return nil
        #else
            guard scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else {
                return nil
            }
            let options = UIScene.ActivationRequestOptions()
            options.requestingScene = scene
            return options
        #endif
    }

    // MARK: - Typing Without Focus

    private var forwardedPresses: [UIPress: UIResponder] = [:]

    /// Captures unconsumed hardware typing when no focus-system item is focused so the first
    /// keystroke on an unfocused tab focuses and reaches the terminal instead of being dropped.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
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

    private var activeTab: TerminalTab? {
        tabManager.activeTab
    }

    private var hasActiveTab: Bool {
        !isShowingModal && activeTab != nil
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(newTab(_:)), #selector(showSettings(_:)), #selector(closeTab(_:)):
            return !isShowingModal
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
        if index == AppMenus.lastTabIndex {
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
        Self.requestNewWindow()
    }

    func closeTab(_: Any?) {
        guard let tab = activeTab else { return closeEmptyWindow() }
        tabManager.requestClose(tab, from: .keyCommand)
    }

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
    }

    func showPreviousTab(_: Any?) {
        tabManager.activateAdjacentTab(offset: -1)
    }

    func selectTab(_ sender: Any?) {
        guard let index = Self.tabIndex(of: sender), let tab = tab(atCommandIndex: index) else { return }
        tabManager.activeTabID = tab.id
    }

    func toggleTabLock(_: Any?) {
        activeTab?.isLocked.toggle()
    }

    func toggleKeyboardLock(_: Any?) {
        activeTab?.isKeyboardLocked.toggle()
    }
}
