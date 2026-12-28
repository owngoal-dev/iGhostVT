//
//  WindowInterfaceState.swift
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

    /// While it is on screen.
    weak var welcome: UIViewController?

    /// From the launch until the welcome has left this window. The keyboard and Settings wait for that.
    var isWelcoming: Bool {
        welcome != nil || Welcome.belongs(to: window)
    }

    @MainActor
    func showSettings(_ page: SettingsRequest) {
        SettingsRequest.pending.send(page)
        showsSettingsSheet = true
    }

    // MARK: - The tab overview

    private var switcherPanel: UIViewController?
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
        let close: () -> Void = { [weak self] in self?.closeSwitcher() }
        #if targetEnvironment(macCatalyst)
            let panel = TabSwitcherPanel(tabManager: tabManager, onClose: close)
        #else
            let panel = TabOverviewController(tabManager: tabManager, interface: self, onClose: close)
        #endif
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
        _ panel: UIViewController,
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
