import AppKit

// The system's alerts on the Mac (iGhostVTMac/Overlays/SystemAlert.swift), with real sheets. What AppKit does not do by
// itself: Escape for a button that is not called Cancel, no answer from a key held down, sheets that go with their
// window, and no window pulled to the front for one.

setbuf(stdout, nil)
NSApplication.shared.setActivationPolicy(.prohibited)

var failures = 0
var answers: [String] = []

@MainActor
func check(_ passed: Bool, _ what: String) {
    failures += passed ? 0 : 1
    print("  \(passed ? "ok  " : "FAILED") \(what)")
}

@MainActor
func wait(_ seconds: Double = 5, until isDone: () -> Bool) {
    let end = Date(timeIntervalSinceNow: seconds)
    while !isDone(), Date() < end {
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
    }
}

@MainActor
func rest() {
    wait(0.3) { false }
}

@MainActor
func makeWindow() -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 40, y: 40, width: 640, height: 420),
        styleMask: [.titled, .closable, .miniaturizable],
        backing: .buffered,
        defer: false,
    )
    window.isReleasedWhenClosed = false
    window.alphaValue = 0.004
    window.ignoresMouseEvents = true
    window.orderBack(nil)
    return window
}

/// What the window server says about a window brought to the front.
@MainActor
func comeToFront(_ window: NSWindow) {
    Front.window = window
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
}

enum Key: UInt16 {
    case returnKey = 36
    case escape = 53
    case space = 49

    var characters: String {
        switch self {
        case .returnKey: "\r"
        case .escape: "\u{1B}"
        case .space: " "
        }
    }
}

@MainActor
func press(_ key: Key, in window: NSWindow, held: Bool = false, _ modifiers: NSEvent.ModifierFlags = []) {
    let target = window.attachedSheet ?? window
    for type in [NSEvent.EventType.keyDown, .keyUp] where !(held && type == .keyUp) {
        Front.send(NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: target.windowNumber,
            context: nil,
            characters: key.characters,
            charactersIgnoringModifiers: key.characters,
            isARepeat: held,
            keyCode: key.rawValue,
        )!)
    }
}

@MainActor
func action(_ title: String, role: AlertAction.Role = .normal, isDefault: Bool = false) -> AlertAction {
    AlertAction(verbatim: title, role: role, isDefault: isDefault)
}

@MainActor
func alert(_ title: String = "Question", _ actions: AlertAction...) -> SystemAlert {
    SystemAlert(verbatim: title, message: "What it is about.", actions: actions)
}

@MainActor
func clipboardQuestion() -> SystemAlert {
    alert("Clipboard", action("Deny", role: .cancel), action("Allow", isDefault: true))
}

@MainActor
func show(_ alert: SystemAlert, in window: NSWindow) {
    answers = []
    alert.present(in: window)
    window.attachedSheet?.alphaValue = 0.004
    rest()
}

@MainActor
func isGone(from window: NSWindow) -> Bool {
    window.attachedSheet == nil && !SystemAlert.isShowing(in: window)
}

@MainActor
func buttons(in window: NSWindow) -> [NSButton] {
    func all(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(all)
    }
    return window.attachedSheet?.contentView.map(all)?.compactMap { $0 as? NSButton }.filter { !$0.isHidden } ?? []
}

extension AlertAction {
    @MainActor
    init(verbatim title: String, role: Role, isDefault: Bool) {
        self.init("\(title)", role: role, isDefault: isDefault) { answers.append(title) }
    }
}

@MainActor
func keys() {
    let window = makeWindow()
    comeToFront(window)

    print("system-alerts: the clipboard is asked for with a key held down")
    show(clipboardQuestion(), in: window)
    for _ in 0 ..< 3 {
        press(.returnKey, in: window, held: true)
    }
    rest()
    check(answers.isEmpty && window.attachedSheet != nil, "a Return from before allows nothing")
    press(.escape, in: window, held: true)
    rest()
    check(answers.isEmpty && window.attachedSheet != nil, "nor does an Escape deny it")
    press(.returnKey, in: window)
    wait { isGone(from: window) }
    check(answers == ["Allow"], "a new Return does")
    show(clipboardQuestion(), in: window)
    press(.escape, in: window)
    wait { isGone(from: window) }
    check(answers == ["Deny"], "Escape denies")
    check(!Front.isListening, "nobody listens in on the keys after it")

    print("system-alerts: the clipboard is asked for while somebody types")
    let unasked = SystemAlert(title: "Clipboard", message: "What it is about.", isUnasked: true, actions: [
        action("Deny", role: .cancel), action("Allow", isDefault: true),
    ])
    answers = []
    unasked.present(in: window)
    window.attachedSheet?.alphaValue = 0.004
    let end = Date(timeIntervalSinceNow: AlertReading.time - 0.1)
    while Date() < end {
        press(.returnKey, in: window)
        press(.escape, in: window)
        wait(0.05) { false }
    }
    check(answers.isEmpty && window.attachedSheet != nil, "no key answers before it can have been read")
    wait(0.2) { false }
    press(.returnKey, in: window)
    wait { isGone(from: window) }
    check(answers == ["Allow"], "a new Return does after that")
    let clicked = SystemAlert(title: "Clipboard", message: "What it is about.", isUnasked: true, actions: [
        action("Deny", role: .cancel), action("Allow", isDefault: true),
    ])
    answers = []
    clicked.present(in: window)
    window.attachedSheet?.alphaValue = 0.004
    buttons(in: window).first { $0.title == "Deny" }?.performClick(nil)
    wait { isGone(from: window) }
    check(answers == ["Deny"], "a click does at once")

    print("system-alerts: closing a tab")
    let cancel = action("Cancel", role: .cancel)
    answers = []
    alert("Close", cancel, action("Close Tab", role: .destructive, isDefault: true)).present(in: window)
    window.attachedSheet?.alphaValue = 0.004
    press(.returnKey, in: window)
    wait { isGone(from: window) }
    check(answers == ["Close Tab"], "Return right after the command closes it")
    show(alert("Close", cancel, action("Close Tab", role: .destructive, isDefault: true)), in: window)
    check(buttons(in: window).allSatisfy { !$0.hasDestructiveAction }, "the default button is an ordinary one")
    press(.returnKey, in: window)
    wait { isGone(from: window) }
    check(answers == ["Close Tab"], "Return closes it")
    show(alert("Close", action("Detach", isDefault: true), action("Terminate", role: .destructive), cancel), in: window)
    check(buttons(in: window).first { $0.title == "Terminate" }?.hasDestructiveAction == true, "Terminate is red")
    press(.returnKey, in: window)
    wait { isGone(from: window) }
    check(answers == ["Detach"], "Return detaches")

    print("system-alerts: moving to Applications")
    show(alert("Move", action("Quit"), action("Move", isDefault: true)), in: window)
    press(.escape, in: window)
    rest()
    check(answers.isEmpty && window.attachedSheet != nil, "Escape does not quit")
    press(.returnKey, in: window)
    wait { isGone(from: window) }
    check(answers == ["Move"], "Return moves it")

    print("system-alerts: nothing to press")
    let progress = SystemAlert(verbatim: "Installing", actions: [])
    show(progress, in: window)
    check(buttons(in: window).isEmpty, "no button")
    progress.title = "Restarting"
    progress.message = "Something to say, over more than one line of the alert, for it to be laid out again."
    rest()
    check(buttons(in: window).isEmpty, "nor after a new text")
    progress.message = "40%"
    let height = window.attachedSheet?.frame.height
    progress.message = ""
    rest()
    check(window.attachedSheet?.frame.height == height, "as high once the percentage is gone")
    for key in [Key.returnKey, .escape, .space] {
        press(key, in: window)
    }
    rest()
    check(window.attachedSheet != nil, "no key takes it down")
    progress.close()
    wait { isGone(from: window) }
    check(isGone(from: window), "closed by the one who showed it")
    window.close()
}

@MainActor
func order() {
    let window = makeWindow()
    comeToFront(window)
    var events: [String] = []
    let observer = NotificationCenter.default.addObserver(
        forName: SystemAlert.didDisappear, object: nil, queue: nil,
    ) { _ in MainActor.assumeIsolated { events.append("gone") } }
    defer { NotificationCenter.default.removeObserver(observer) }

    print("system-alerts: one at a time")
    show(alert("One", AlertAction("OK") { events.append("answer") }), in: window)
    press(.returnKey, in: window)
    wait { isGone(from: window) }
    check(events == ["answer", "gone"], "the answer runs before it is said to be gone: \(events)")

    events = []
    let first = alert("First"), second = alert("Second"), third = alert("Third")
    first.onDismissUnanswered = { events.append("first unanswered") }
    second.onDismissUnanswered = { events.append("second unanswered") }
    show(first, in: window)
    second.present(in: window)
    third.present(in: window)
    check(SystemAlert.isShowing(in: window), "one is showing in between")
    wait { events.count == 4 && window.attachedSheet != nil }
    window.attachedSheet?.alphaValue = 0.004
    check(Set(events) == ["first unanswered", "second unanswered", "gone"] && events.count == 4, "a new one takes the place of the others: \(events)")
    events = []
    third.close { events.append(isGone(from: window) ? "closed" : "closed too early") }
    wait { events.count == 2 }
    check(events == ["closed", "gone"], "closed without an answer: \(events)")

    events = []
    alert("Nowhere").present(in: nil)
    check(events == ["gone"], "one that cannot be shown is gone")
    window.close()
}

@MainActor
func windows() {
    print("system-alerts: a window behind")
    let window = makeWindow(), front = makeWindow()
    comeToFront(front)
    show(clipboardQuestion(), in: window)
    check(window.attachedSheet == nil && SystemAlert.isShowing(in: window), "waits, and counts")
    let gone = alert("Tab")
    gone.onDismissUnanswered = { answers.append("unanswered") }
    gone.present(in: window)
    check(answers == ["Deny"], "one that takes its place has it denied")
    gone.close()
    check(isGone(from: window), "one whose tab has gone is taken back")

    window.miniaturize(nil)
    wait { window.isMiniaturized }
    show(clipboardQuestion(), in: window)
    check(window.isMiniaturized && window.attachedSheet == nil, "one in the Dock stays there")
    window.deminiaturize(nil)
    wait { !window.isMiniaturized }
    comeToFront(window)
    wait { window.attachedSheet != nil }
    window.attachedSheet?.alphaValue = 0.004
    check(window.attachedSheet != nil, "asks once it is in front")

    print("system-alerts: the window closes")
    window.close()
    wait { !answers.isEmpty }
    check(answers == ["Deny"] && isGone(from: window), "under an alert: denied")
    let other = makeWindow()
    show(clipboardQuestion(), in: other)
    other.close()
    check(answers == ["Deny"] && isGone(from: other), "with one waiting: denied")

    print("system-alerts: over a page of settings")
    comeToFront(front)
    let page = NSWindow(contentViewController: NSViewController())
    page.isReleasedWhenClosed = false
    page.contentViewController?.view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    page.alphaValue = 0.004
    front.beginSheet(page)
    rest()
    show(clipboardQuestion(), in: front)
    check(page.attachedSheet != nil && SystemAlert.isShowing(in: front), "on the page, not under it")
    page.attachedSheet?.alphaValue = 0.004
    front.endSheet(page)
    wait { !answers.isEmpty }
    check(answers == ["Deny"] && isGone(from: front), "the page goes: denied")
    front.close()
}

@MainActor
final class Quitting: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        check(answers == ["Deny"], "the question is denied")
        finish()
    }
}

@MainActor
func finish() -> Never {
    guard failures == 0 else {
        print("system-alerts: \(failures) failed")
        exit(1)
    }
    print("system-alerts: all checks passed")
    exit(0)
}

@MainActor
func quit() {
    print("system-alerts: quitting under an alert")
    let delegate = Quitting(), window = makeWindow()
    NSApp.delegate = delegate
    comeToFront(window)
    show(clipboardQuestion(), in: window)
    NSApp.terminate(nil)
    withExtendedLifetime(delegate) {
        check(false, "the app may quit")
    }
}

Front.pretend()
keys()
order()
windows()
quit()
finish()
