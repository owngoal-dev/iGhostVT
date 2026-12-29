//
//  AppWindows.swift
//  iGhostVT
//

import AppKit

/// The open terminal windows, and what the rest of the app asks of them.
@MainActor
enum AppWindows {
    static let supportsMultipleWindows = true

    /// The one used last comes first. Each window lives as long as it is listed here.
    private(set) static var controllers: [TerminalWindowController] = []

    static func add(_ controller: TerminalWindowController) {
        controllers.insert(controller, at: 0)
    }

    static func remove(_ controller: TerminalWindowController) {
        controllers.removeAll { $0 === controller }
    }

    static func noteFront(_ controller: TerminalWindowController) {
        guard controllers.first !== controller, let index = controllers.firstIndex(where: { $0 === controller }) else {
            return
        }
        controllers.insert(controllers.remove(at: index), at: 0)
    }

    static func controller(of tabManager: TabManager) -> TerminalWindowController? {
        controllers.first { $0.tabManager === tabManager }
    }

    /// Those in the Dock come last.
    static func tabManagers() -> [TabManager] {
        let isMinimized = { (controller: TerminalWindowController) in controller.window?.isMiniaturized == true }
        return (controllers.filter { !isMinimized($0) } + controllers.filter(isMinimized)).map(\.tabManager)
    }

    /// Whether the window is still on screen, so an alert in it would be seen.
    static func isFront(_ window: PlatformWindow) -> Bool {
        window.isVisible
    }

    /// A popover is a window of its own; it stands for the one it hangs from.
    static var keyWindow: PlatformWindow? {
        guard var window = NSApp.keyWindow ?? NSApp.mainWindow ?? controllers.first?.window else { return nil }
        while let parent = window.parent {
            window = parent
        }
        return window
    }

    static func bringForward(_ tabManager: TabManager) {
        guard let window = controller(of: tabManager)?.window else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func openWindow() {
        TerminalWindowController(moving: nil, origin: nil).open()
    }

    static func openWindow(for tab: TerminalTab, from tabManager: TabManager, at origin: CGPoint?) {
        guard TabWindowMove.canMove(tab, in: tabManager), let source = TabWindowMove.source(ofTab: tab.id) else {
            return
        }
        TerminalWindowController(moving: source, origin: origin).open()
    }

    /// Hidden now, closed a turn later: the tab that emptied the window may have been dragged out of it, and that drag
    /// is still running in one of its views.
    static func closeWindow(of tabManager: TabManager) {
        guard let controller = controller(of: tabManager) else { return }
        remove(controller)
        controller.window?.orderOut(nil)
        DispatchQueue.main.async {
            controller.window?.close()
        }
    }

    static func showRemoteAccess(in _: TabManager?) {
        SettingsWindow.open(showing: .remote)
    }

    /// Where Settings has the terminal's font.
    static func showFonts(in _: PlatformWindow?) {
        SettingsWindow.open(showing: .appearance)
    }

    static func rebuildMenus() {
        MainMenu.updateShortcuts()
    }
}
