import AppKit

// The keys of an alert on the Mac (iGhostVTMac/Overlays/AlertCard.swift): Escape and ⌘. press the button that cancels,
// in the window they were typed in, and nothing of that press goes on to the terminal. No window goes on the screen.

var failures: [String] = []

@MainActor
func check(_ passed: Bool, _ description: String, _ detail: @autoclosure () -> String = "") {
    if passed {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description) \(detail())")
        failures.append(description)
    }
}

@MainActor
func wait(until condition: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: 5)
    while !condition(), Date() < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }
}

/// Counts the beeps: AppKit beeps for a key press nobody wanted.
final class TestWindow: NSWindow {
    let terminal = LockableTerminalView()
    var beeps = 0

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false,
        )
        isReleasedWhenClosed = false
        contentView?.addSubview(terminal)
        makeFirstResponder(terminal)
    }

    override func noResponder(for _: Selector) {
        beeps += 1
    }

    var isAsking: Bool {
        AlertViewController.isShowing(in: self)
    }

    /// As `FocusKeeper` does once an alert is gone.
    func waitForTerminal() {
        wait { !isAsking }
        makeFirstResponder(terminal)
    }
}

enum Key: UInt16 {
    case escape = 53, returnKey = 36, period = 47

    var characters: String {
        switch self {
        case .escape: "\u{1B}"
        case .returnKey: "\r"
        case .period: "."
        }
    }
}

@MainActor
func event(
    _ key: Key,
    _ type: NSEvent.EventType = .keyDown,
    _ modifiers: NSEvent.ModifierFlags = [],
    isARepeat: Bool = false,
    in window: NSWindow,
) -> NSEvent {
    NSEvent.keyEvent(
        with: type,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,
        context: nil,
        characters: key.characters,
        charactersIgnoringModifiers: key.characters,
        isARepeat: isARepeat,
        keyCode: key.rawValue,
    )!
}

/// The way AppKit sends a key in an app in front, which this one never is.
@MainActor
func send(
    _ key: Key,
    _ type: NSEvent.EventType = .keyDown,
    _ modifiers: NSEvent.ModifierFlags = [],
    isARepeat: Bool = false,
    to window: NSWindow,
) {
    let event = event(key, type, modifiers, isARepeat: isARepeat, in: window)
    guard !HeldKey.takes(event) else { return }
    if type == .keyDown, modifiers.contains(.command),
       window.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true
    {
        return
    }
    window.sendEvent(event)
}

var answers: [String] = []

@MainActor
func alert(_ buttons: (title: String, kind: AlertAction.Kind)...) -> AlertViewController {
    AlertViewController(
        content: AlertContent(title: "Title", message: "Message"),
        actions: buttons.map { button in
            AlertAction(verbatim: button.title, kind: button.kind) { answers.append(button.title) }
        },
    )
}

@MainActor
func checkIgnored(_ alert: AlertViewController, _ description: String) {
    let window = TestWindow()
    answers = []
    alert.present(in: window)
    send(.escape, to: window)
    send(.escape, .keyUp, to: window)
    send(.period, .keyDown, .command, to: window)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
    check(answers.isEmpty && window.isAsking, "\(description) stays", "\(answers)")
    check(window.beeps == 0, "without a beep", "\(window.beeps)")
    alert.close()
    wait { !window.isAsking }
}

NSApplication.shared.setActivationPolicy(.prohibited)

print("alert-keys: Escape cancels")
do {
    let window = TestWindow()
    alert(("Cancel", .normal), ("Close Tab", .highlighted)).present(in: window)
    send(.escape, to: window)
    window.waitForTerminal()
    check(answers == ["Cancel"], "Cancel before the default button", "\(answers)")
    send(.escape, isARepeat: true, to: window)
    send(.escape, .keyUp, to: window)
    check(window.terminal.keys.isEmpty, "the rest of the press stays out of the terminal", "\(window.terminal.keys)")
    send(.escape, to: window)
    send(.escape, .keyUp, to: window)
    check(window.terminal.keys == ["down 53", "up 53"], "the next one is the terminal's", "\(window.terminal.keys)")
    check(window.beeps == 0, "without a beep", "\(window.beeps)")

}

print("alert-keys: wherever the cancelling button is")
do {
    var window = TestWindow()
    answers = []
    alert(("Detach", .highlighted), ("Terminate", .filled), ("Cancel", .normal)).present(in: window)
    send(.escape, to: window)
    window.waitForTerminal()
    check(answers == ["Cancel"], "Cancel below two others", "\(answers)")

    window = TestWindow()
    answers = []
    alert(("Cancel", .normal)).present(in: window)
    send(.escape, to: window)
    window.waitForTerminal()
    check(answers == ["Cancel"], "Cancel alone", "\(answers)")
}

print("alert-keys: ⌘. is Escape")
do {
    let window = TestWindow()
    let menu = NSMenu()
    menu.addItem(withTitle: "Hide", action: #selector(NSApplication.hide(_:)), keyEquivalent: ".")
    NSApp.mainMenu = NSMenu()
    NSApp.mainMenu?.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = menu
    answers = []
    alert(("Deny", .normal), ("Allow", .highlighted)).present(in: window)
    send(.period, .keyDown, .command, to: window)
    window.waitForTerminal()
    check(answers == ["Deny"], "ahead of a menu command with that key", "\(answers)")
    send(.period, isARepeat: true, to: window)
    send(.period, .keyUp, to: window)
    check(window.terminal.keys.isEmpty, "the rest of the press types nothing", "\(window.terminal.keys)")
    NSApp.mainMenu = nil
}

print("alert-keys: nothing to cancel")
do {
    checkIgnored(alert(("Done", .highlighted)), "an alert with Done alone")
    checkIgnored(alert(), "one without buttons")
    let relocation = alert(("Quit", .normal), ("Move", .highlighted))
    relocation.cancelAction = nil
    checkIgnored(relocation, "one that quits instead")
}

print("alert-keys: one press, one alert")
do {
    let front = TestWindow(), other = TestWindow()
    answers = []
    alert(("Front", .normal), ("OK", .highlighted)).present(in: front)
    alert(("Other", .normal), ("OK", .highlighted)).present(in: other)
    send(.escape, to: front)
    wait { !front.isAsking }
    check(answers == ["Front"] && other.isAsking, "the other window's is left alone", "\(answers)")

    answers = []
    alert(("Next", .normal), ("OK", .highlighted)).present(in: front)
    send(.escape, isARepeat: true, to: front)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    check(answers.isEmpty && front.isAsking, "a key still held does not answer the next one", "\(answers)")
}

print("alert-keys: Return held down")
do {
    let window = TestWindow()
    answers = []
    alert(("Deny", .normal), ("Allow", .highlighted)).present(in: window)
    send(.returnKey, to: window)
    window.waitForTerminal()
    send(.returnKey, isARepeat: true, to: window)
    send(.returnKey, .keyUp, to: window)
    check(answers == ["Allow"], "presses the default button once", "\(answers)")
    check(window.terminal.keys.isEmpty, "and stays out of the terminal", "\(window.terminal.keys)")

    alert(("Done", .highlighted)).present(in: window)
    send(.returnKey, to: window)
    NSApp.sendEvent(event(.returnKey, .keyUp, in: window))
    check(!HeldKey.takes(event(.returnKey, .keyUp, in: window)), "AppKit has shown it the release")
}

if failures.isEmpty {
    print("alert-keys: all checks passed")
} else {
    print("alert-keys: \(failures.count) failed")
    exit(1)
}
