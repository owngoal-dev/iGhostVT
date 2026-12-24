import AppKit

// What the alerts ask of the rest of the app.

typealias PlatformWindow = NSWindow

/// Notes the keys that reach it.
final class LockableTerminalView: NSView {
    var keys: [String] = []

    override var acceptsFirstResponder: Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        keys.append("down \(event.keyCode)")
    }

    override func keyUp(with event: NSEvent) {
        keys.append("up \(event.keyCode)")
    }
}

enum TerminalDrop {
    static let types: [NSPasteboard.PasteboardType] = [.fileURL]
}

@MainActor
enum MainMenu {
    @discardableResult
    static func perform(_ event: NSEvent) -> Bool {
        NSApp.mainMenu?.performKeyEquivalent(with: event) == true
    }
}

enum WindowTranslucency {
    static let isEnabled = false
}

enum AppLog {
    enum Category { case app }
    static func warning(_: Category, _ message: String) {
        print("  log  \(message)")
    }
}
