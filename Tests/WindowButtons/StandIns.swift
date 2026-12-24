import AppKit

// What `TerminalWindow` asks of the rest of the app.

@MainActor
final class WindowInterfaceState {
    let isSwitcherShowing = false
    func closeSwitcher() {}
}

@MainActor
final class FocusKeeper {
    func terminalForTyping() -> NSView? {
        nil
    }
}

@MainActor
enum MainMenu {
    static func perform(_: NSEvent) -> Bool {
        false
    }
}

enum TabStripView {
    static let height: CGFloat = 43
}
