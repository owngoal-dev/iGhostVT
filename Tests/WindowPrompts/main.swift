import Combine
import Foundation
import GhosttyTerminal

/// A window asks one question at a time (iGhostVT/Backend/Presentation/WindowPrompts.swift), and a question goes away
/// with the tab it is about. The alerts here only keep their buttons.
final class PlatformWindow {
    var shown: SystemAlert?
}

@MainActor
final class SystemAlert {
    static let didDisappear = Notification.Name("alertDidDisappear")

    let title: String
    private let answers: [String: () -> Void]
    private weak var window: PlatformWindow?

    init(_ title: String, answers: [String: () -> Void]) {
        self.title = title
        self.answers = answers
    }

    static func isShowing(in window: PlatformWindow) -> Bool {
        window.shown != nil
    }

    func present(in window: PlatformWindow?) {
        if window?.shown != nil {
            log.append("\(title) took another's place")
        }
        self.window = window
        window?.shown = self
    }

    func press(_ button: String) {
        leave { self.answers[button]?() }
    }

    func close(then completion: (() -> Void)? = nil) {
        leave { completion?() }
    }

    private func leave(then completion: @escaping () -> Void) {
        DispatchQueue.main.async { [self] in
            window?.shown = nil
            completion()
            NotificationCenter.default.post(name: Self.didDisappear, object: self)
        }
    }
}

@MainActor
final class TerminalTab {
    let id = UUID()
    let name: String

    init(_ name: String) {
        self.name = name
    }
}

@MainActor
final class TabManager {
    @Published var closeRequest: TerminalTab?
    @Published var clipboardRequests: [(tab: UUID, request: TerminalClipboardConfirmationRequest)] = []

    func ask(_ name: String, in tab: TerminalTab) {
        clipboardRequests.append((tab.id, TerminalClipboardConfirmationRequest(name) { allowed in
            log.append("\(name) \(allowed ? "allowed" : "denied")")
        }))
    }

    func finish(_ request: TerminalClipboardConfirmationRequest, allowed _: Bool) {
        clipboardRequests.removeAll { $0.request === request }
    }

    func remove(_ tab: TerminalTab) {
        if closeRequest === tab {
            closeRequest = nil
        }
        clipboardRequests.removeAll { $0.tab == tab.id }
    }
}

@MainActor
final class MacLaunchAgent {
    enum Status { case enabled, needsRelocation }

    static let shared = MacLaunchAgent()
    @Published var status = Status.enabled
}

@MainActor
final class UpdateNotice {
    static let shared = UpdateNotice()
    @Published var isPending = false
}

@MainActor
enum PromptAlerts {
    static func closeTab(_ tab: TerminalTab, in _: TabManager, finish: @escaping () -> Void) -> SystemAlert {
        SystemAlert("close \(tab.name)", answers: ["Close": {
            finish()
            log.append("closed \(tab.name)")
        }, "Cancel": finish])
    }

    static func clipboard(
        _ request: TerminalClipboardConfirmationRequest,
        finish: @escaping (_ allowed: Bool) -> Void,
    ) -> SystemAlert {
        SystemAlert("clipboard \(request.name)", answers: ["Allow": {
            request.respond(allow: true)
            finish(true)
        }])
    }

    static func relocation(_: MacLaunchAgent, finish: @escaping () -> Void) -> SystemAlert {
        SystemAlert("move", answers: ["Move": finish])
    }

    static func updated(finish: @escaping () -> Void) -> SystemAlert {
        SystemAlert("updated", answers: ["Later": finish])
    }
}

var log: [String] = []
var failures = 0

@MainActor
func expect(_ window: PlatformWindow, _ alert: String?, _ what: String, _ events: [String] = []) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    let passed = window.shown?.title == alert && log == events
    if !passed {
        failures += 1
        print("  FAIL \(what): shows \(window.shown?.title ?? "nothing"), \(log)")
    } else {
        print("  ok   \(what)")
    }
    log = []
}

@MainActor
func run() {
    let window = PlatformWindow(), manager = TabManager(), first = TerminalTab("1")
    let prompts = WindowPrompts(tabManager: manager, window: window) { log.append("answered") }

    print("window-prompts: one after another")
    UpdateNotice.shared.isPending = true
    MacLaunchAgent.shared.status = .needsRelocation
    manager.ask("a", in: first)
    manager.ask("b", in: first)
    manager.closeRequest = first
    expect(window, "close 1", "the tab first")
    window.shown?.press("Cancel")
    expect(window, "clipboard a", "then the clipboard")
    window.shown?.press("Allow")
    expect(window, "clipboard b", "one request after the other", ["a allowed"])
    window.shown?.press("Allow")
    expect(window, "move", "then the move", ["b allowed"])
    window.shown?.press("Move")
    expect(window, "updated", "then the update; the move is asked once")
    window.shown?.press("Later")
    expect(window, nil, "answered once, after the last", ["answered"])

    print("window-prompts: a question goes with its tab")
    manager.closeRequest = first
    expect(window, "close 1", "asks")
    manager.remove(first)
    expect(window, nil, "the tab ended by itself: nothing left to close", ["answered"])
    let second = TerminalTab("2"), third = TerminalTab("3")
    manager.ask("c", in: second)
    manager.ask("d", in: third)
    expect(window, "clipboard c", "asks")
    manager.remove(second)
    expect(window, "clipboard d", "denied, and the next one is asked", ["c denied"])
    manager.remove(TerminalTab("4"))
    expect(window, "clipboard d", "stays when another tab ends")
    window.shown?.press("Allow")
    expect(window, nil, "and gets its own answer", ["d allowed", "answered"])
    withExtendedLifetime(prompts) {}
}

MainActor.assumeIsolated {
    run()
    exit(failures == 0 ? 0 : 1)
}
