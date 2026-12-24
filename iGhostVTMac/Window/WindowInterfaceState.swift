//
//  WindowInterfaceState.swift
//  iGhostVT
//

import Combine
import Foundation

/// What one window shows besides its tabs, shared between the menu commands and the views.
@MainActor
final class WindowInterfaceState: ObservableObject {
    /// `Sidebar.width` was stored by an interface drawn at 77%, and still is, so an older app reads it the same.
    static let scale = 0.77

    @Published var sidebar = SidebarState()

    weak var tabManager: TabManager?
    weak var window: PlatformWindow?
    weak var overview: OverviewPresenter?

    var showsSidebar: Bool {
        get { sidebar.showsSidebar }
        set {
            guard sidebar.showsSidebar != newValue else { return }
            sidebar.showsSidebar = newValue
        }
    }

    /// In this window's points.
    var sidebarWidth: Double {
        get { Self.shownWidth(of: sidebar) }
        set {
            let stored = SidebarState.clampWidth(newValue / Self.scale)
            guard sidebar.sidebarWidth != stored else { return }
            sidebar.sidebarWidth = stored
        }
    }

    static func shownWidth(of sidebar: SidebarState) -> Double {
        (sidebar.sidebarWidth * scale).rounded()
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

    // MARK: - The tab overview

    var isSwitcherShowing: Bool {
        overview?.isShowing ?? false
    }

    /// A Mac has no keyboard to raise again.
    let keyboardVisibleBeforeSwitcher = false

    func openSwitcher() {
        overview?.open()
    }

    func toggleSwitcher() {
        if isSwitcherShowing {
            closeSwitcher()
        } else {
            openSwitcher()
        }
    }

    /// `action` runs once no overview is left over the tabs.
    func closeSwitcher(then action: (() -> Void)? = nil) {
        if let overview {
            overview.close(then: action)
        } else {
            action?()
        }
    }
}
