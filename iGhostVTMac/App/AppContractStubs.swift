//
//  AppContractStubs.swift
//  iGhostVT
//

import AppKit

// The least that lets everything calling these compile. mac-shell replaces this file with the real ones.

@main
@MainActor
enum AppMain {
    static func main() {
        NSApplication.shared.run()
    }
}

@MainActor
enum AppWindows {
    static var supportsMultipleWindows: Bool {
        true
    }

    static var keyWindow: PlatformWindow? {
        nil
    }

    static func tabManagers() -> [TabManager] {
        []
    }

    static func isFront(_: PlatformWindow) -> Bool {
        false
    }

    static func bringForward(_: TabManager) {}
    static func openWindow() {}
    static func openWindow(for _: TerminalTab, from _: TabManager, at _: CGPoint?) {}
    static func closeWindow(of _: TabManager) {}
    static func showRemoteAccess(in _: TabManager?) {}
    static func rebuildMenus() {}
}

@MainActor
enum AppTermination {
    static func terminate() {}
}

@MainActor
enum MacAccentColor {
    static func install() {}
    static func update(_: InterfaceAccent.Pair) {}
}
