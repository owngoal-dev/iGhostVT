//
//  TerminalWindowController.swift
//  iGhostVT
//

import AppKit
import Combine
import GhosttyTerminal

/// One terminal window: its tabs, its views, and the menu commands that act on them.
final class TerminalWindowController: NSWindowController {
    private static let frameName = "TerminalWindow"
    private static var hasOpenedWindow = false

    let tabManager = TabManager()
    let interface = WindowInterfaceState()

    private let focus: FocusKeeper
    private let overview: OverviewPresenter
    private let origin: CGPoint?
    private let isOnlyWindow = AppWindows.controllers.isEmpty
    private var prompts: WindowPrompts?
    private var subscriptions: Set<AnyCancellable> = []
    private var titleChanges: AnyCancellable?
    /// A popover or sheet of this window's has the keyboard: getting it back is not somebody coming to the window.
    private var lentKeyboard = false

    init(moving source: TabWindowMove.Source?, origin: CGPoint?) {
        self.origin = origin
        // The first window takes every session of the last run.
        let source = Self.hasOpenedWindow ? source : nil
        Self.hasOpenedWindow = true
        tabManager.populate(moving: source, isOnlyWindow: isOnlyWindow)

        focus = FocusKeeper(tabManager: tabManager, interface: interface)
        let content = WindowContentView(tabManager: tabManager, interface: interface, focus: focus)
        overview = OverviewPresenter(
            tabManager: tabManager,
            interface: interface,
            focus: focus,
            covering: content.stage,
        )
        let window = TerminalWindow(interface: interface, focus: focus)
        interface.tabManager = tabManager
        interface.window = window
        interface.overview = overview
        super.init(window: window)
        shouldCascadeWindows = false
        window.delegate = self
        // Sized first: a terminal that enters a window builds its grid for the size it has.
        place(window, besides: AppWindows.controllers.first?.window)
        content.frame = NSRect(origin: .zero, size: window.frame.size)
        window.contentView = content
        prompts = WindowPrompts(tabManager: tabManager, window: window) { [weak self] in
            self?.focus.update()
        }
        observe()
        followActiveTab()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Opening

    func open() {
        guard let window = window as? TerminalWindow else { return }
        AppWindows.add(self)
        window.placeButtons()
        window.makeKeyAndOrderFront(nil)
        WindowTranslucency.apply(to: window)
        AppearancePreference.applyToWindows()
        InterfaceAccent.applyToWindows()
        noteActive()
    }

    /// Alone, where the last one was. Another opens at the default size a step away, or where a tab was let go.
    private func place(_ window: NSWindow, besides front: NSWindow?) {
        if let origin {
            window.setFrameTopLeftPoint(origin)
        } else if let front {
            window.setFrameTopLeftPoint(front.cascadeTopLeft(from: .zero))
        } else if !window.setFrameUsingName(Self.frameName) {
            window.center()
        }
        if isOnlyWindow {
            window.setFrameAutosaveName(Self.frameName)
        }
    }

    private func observe() {
        tabManager.didChange.sink { [weak self] _ in
            self?.followActiveTab()
        }.store(in: &subscriptions)
        MacLaunchAgent.shared.$status
            .removeDuplicates()
            .dropFirst()
            // Sent ahead of the change, which everything below reads.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.agentDidChange(to: status)
            }.store(in: &subscriptions)
        let center = NotificationCenter.default
        center.publisher(for: SystemAlert.didDisappear)
            // The next alert of a queue comes up in the same turn.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.focus.update()
            }.store(in: &subscriptions)
        center.publisher(for: NSWindow.didBecomeKeyNotification).sink { [weak self] notification in
            guard let self, let window, let key = notification.object as? NSWindow, key !== window else { return }
            lentKeyboard = key.parent === window || key.sheetParent === window
        }.store(in: &subscriptions)
        center.publisher(for: NSApplication.didResignActiveNotification).sink { [weak self] _ in
            self?.lentKeyboard = false
        }.store(in: &subscriptions)
    }

    private func followActiveTab() {
        let tab = tabManager.activeTab
        titleChanges = tab?.retitles.sink { [weak self] _ in
            self?.updateTitle()
        }
        updateTitle()
    }

    /// Nobody sees it on the window; the Window menu, Mission Control and VoiceOver name the window by it.
    private func updateTitle() {
        let title = tabManager.activeTab.map { TitleGlyphs.asText($0.displayTitle) } ?? AppEdition.displayName
        if window?.title != title {
            window?.title = title
        }
    }

    // MARK: - The helper, and coming to the front

    private func agentDidChange(to status: MacLaunchAgent.Status) {
        switch status {
        case .enabled:
            if isActive {
                tabManager.noteSceneActive()
            }
            tabManager.retryFailedTabs()
            tabManager.resumeLeftovers()
            HostSessionWatcher.shared.check()
        case .rebinding:
            break
        default:
            tabManager.openOwedFreshTab()
        }
        focus.update()
    }

    private var isActive: Bool {
        NSApp.isActive && window?.isVisible == true
    }

    func appBecameActive() {
        tabManager.reconnectRemoteTabs()
        noteActive()
    }

    /// An app started in the background connects nothing: its sessions may be in use on another device.
    private func noteActive() {
        guard isActive else { return }
        MacLaunchAgent.shared.refresh()
        guard MacLaunchAgent.shared.isReady else { return }
        tabManager.noteSceneActive()
    }

    // MARK: - What the commands act on

    private var activeTab: TerminalTab? {
        tabManager.activeTab
    }

    private var isShowingModal: Bool {
        guard let window else { return true }
        return interface.isSwitcherShowing || window.attachedSheet != nil || SystemAlert.isShowing(in: window)
    }

    private func tab(for sender: Any?) -> TerminalTab? {
        guard let index = (sender as? NSMenuItem)?.representedObject as? Int else { return nil }
        let tabs = tabManager.tabs
        if index == KeyShortcuts.lastTabIndex {
            return tabs.last
        }
        return tabs.indices.contains(index) ? tabs[index] : nil
    }
}

// MARK: - NSWindowDelegate

extension TerminalWindowController: NSWindowDelegate {
    func windowDidBecomeKey(_: Notification) {
        AppWindows.noteFront(self)
        focus.update()
        guard !lentKeyboard else {
            lentKeyboard = false
            return
        }
        noteActive()
        // The person came to this window, from another app or another window. Its front tab alone may take its session
        // back: armed too, one behind would do so whenever it came to the front, with nobody here.
        activeTab?.store.armForegroundTakeover()
    }

    func windowDidDeminiaturize(_: Notification) {
        noteActive()
    }

    /// Menu commands such as Paste reach the first responder of a window under an alert.
    func windowWillBeginSheet(_: Notification) {
        focus.update()
    }

    /// The window can be key again before its sheet is off it.
    func windowDidEndSheet(_: Notification) {
        focus.update()
    }

    func windowDidResize(_: Notification) {
        (window as? TerminalWindow)?.placeButtons()
    }

    func windowDidExitFullScreen(_: Notification) {
        (window as? TerminalWindow)?.placeButtons()
    }

    /// The sessions stay with the daemon, for the next window to take.
    func windowWillClose(_: Notification) {
        subscriptions = []
        titleChanges = nil
        window?.setFrameAutosaveName("")
        AppWindows.remove(self)
        tabManager.detachAllTabs()
        prompts = nil
        // AppKit is not done with the window yet.
        DispatchQueue.main.async {
            withExtendedLifetime(self) {}
        }
    }
}

// MARK: - Menu commands

extension TerminalWindowController: AppCommandResponder, NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let hasActiveTab = !isShowingModal && activeTab != nil
        switch menuItem.action {
        case #selector(newTab(_:)), #selector(showSettings(_:)):
            return !isShowingModal
        case #selector(closeTab(_:)):
            menuItem.title = activeTab == nil
                ? NSLocalizedString("Close Window", comment: "Menu item: closes the window")
                : NSLocalizedString("Close Tab", comment: "Menu item: closes the active terminal tab")
            return !isShowingModal
        case #selector(toggleTabSwitcher(_:)):
            menuItem.title = interface.isSwitcherShowing
                ? NSLocalizedString("Exit Tab Overview", comment: "Menu item: closes the tab overview")
                : NSLocalizedString("Show All Tabs", comment: "Menu item: opens the tab overview")
            return !isShowingModal || interface.isSwitcherShowing
        case #selector(toggleTabSidebar(_:)):
            menuItem.title = interface.showsSidebar
                ? NSLocalizedString("Hide Sidebar", comment: "Menu item: hides the tab sidebar")
                : NSLocalizedString("Show Sidebar", comment: "Menu item: shows the tab sidebar")
            return !isShowingModal
        case #selector(selectTab(_:)):
            return hasActiveTab && tab(for: menuItem) != nil
        case #selector(increaseFontSize(_:)):
            return hasActiveTab && activeTab?.fontSize.canStep(by: 1) == true
        case #selector(decreaseFontSize(_:)):
            return hasActiveTab && activeTab?.fontSize.canStep(by: -1) == true
        case #selector(resetFontSize(_:)):
            return hasActiveTab && activeTab?.attributes.fontOffset != 0
        case #selector(toggleTabLock(_:)):
            menuItem.state = activeTab?.isLocked == true ? .on : .off
            return hasActiveTab
        case #selector(exportTabText(_:)),
             #selector(clearScreen(_:)),
             #selector(showNextTab(_:)),
             #selector(showPreviousTab(_:)):
            return hasActiveTab
        case #selector(findInTerminal(_:)),
             #selector(findNextMatch(_:)),
             #selector(findPreviousMatch(_:)),
             #selector(findSelection(_:)):
            return hasActiveTab && activeTab?.isCoveredByStatusAlert == false
        case #selector(toggleKeyboardLock(_:)):
            return false
        default:
            return true
        }
    }

    // MARK: File

    /// ⌘N, the hidden item, starts over at home; ⌘T goes on where the active tab is.
    func newTab(_ sender: Any?) {
        if (sender as? NSMenuItem)?.isHidden == true {
            tabManager.newTab(.home)
        } else {
            tabManager.newTab(besideActiveTab: true)
        }
    }

    func newWindow(_: Any?) {
        AppWindows.openWindow()
    }

    func closeTab(_: Any?) {
        if let activeTab {
            tabManager.requestClose(activeTab, from: .keyCommand)
        } else if AppWindows.controllers.count > 1 {
            closeWindow(nil)
        } else {
            AppTermination.terminate()
        }
    }

    func closeWindow(_: Any?) {
        window?.performClose(nil)
    }

    func exportTabText(_: Any?) {
        guard let activeTab, let window else { return }
        TabPageExport.exportText(of: activeTab, in: window)
    }

    func showSettings(_: Any?) {
        SettingsWindow.open(showing: nil)
    }

    // MARK: View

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
        activeTab?.terminal.performBindingAction("clear_screen")
    }

    // MARK: Find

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
        activeTab?.terminal.performBindingAction("search_selection")
    }

    // MARK: Window

    func showNextTab(_: Any?) {
        tabManager.activateAdjacentTab(offset: 1)
    }

    func showPreviousTab(_: Any?) {
        tabManager.activateAdjacentTab(offset: -1)
    }

    func selectTab(_ sender: Any?) {
        guard let tab = tab(for: sender) else { return }
        tabManager.activeTabID = tab.id
    }

    func toggleTabLock(_: Any?) {
        activeTab?.isLocked.toggle()
    }

    /// The Mac has none; the menu does not offer it.
    func toggleKeyboardLock(_: Any?) {}
}
