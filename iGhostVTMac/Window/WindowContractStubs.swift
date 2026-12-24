//
//  WindowContractStubs.swift
//  iGhostVT
//

import AppKit
import Combine

// The least that lets everything calling these compile. mac-shell replaces this file with the real ones.

@MainActor
final class WindowInterfaceState: ObservableObject {
    @Published var sidebar = SidebarState()

    weak var tabManager: TabManager?
    weak var window: PlatformWindow?

    var showsSidebar = true
    var sidebarWidth = 231.0
    let isSwitcherShowing = false
    let keyboardVisibleBeforeSwitcher = false

    func isDeviceCollapsed(_: String) -> Bool {
        false
    }

    func toggleDeviceCollapsed(_: String) {}
    func expandDevice(_: String) {}
    func openSwitcher() {}
    func toggleSwitcher() {}

    func closeSwitcher(then action: (() -> Void)? = nil) {
        action?()
    }
}

final class TerminalWindowController: NSWindowController {
    let tabManager = TabManager()
    let interface = WindowInterfaceState()

    init(moving _: TabWindowMove.Source?, origin _: CGPoint?) {
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
