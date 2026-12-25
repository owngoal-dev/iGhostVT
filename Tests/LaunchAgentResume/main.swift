import Combine
import Foundation

// What a window does while the Mac helper is replaced by the one of an update, and once that is back
// (iGhostVT/Backend/Session/TabManager+LaunchAgent.swift), with the real TabManager and DaemonSessionDirectory. The
// status is `@Published`, as the app's is: sent ahead of the write.

var failures = 0

@MainActor
func check(_ passed: Bool, _ what: String, _ manager: TabManager) {
    failures += passed ? 0 : 1
    let sessions = manager.tabs.map { $0.daemonSessionID.map(String.init) ?? "new" }
    print("  \(passed ? "ok  " : "FAIL") \(what): \(sessions), asked \(Helper.questions) time(s)")
}

/// The turns of the main queue that the helper's answer takes.
@MainActor
func settle() {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
}

@MainActor
func sessions(_ manager: TabManager) -> [UInt64?] {
    manager.tabs.map(\.daemonSessionID)
}

/// Opens windows while the helper is being replaced.
@MainActor
func launch(windows: Int = 1, held: [UInt64], isActive: Bool = true) -> [(manager: TabManager, follows: AnyCancellable)] {
    MacLaunchAgent.shared.status = .rebinding
    Helper.held = held
    Helper.questions = 0
    HostSessionWatcher.shared.checks = 0
    let opened = (0 ..< windows).map { index in
        let manager = TabManager()
        AppWindows.managers.append(manager)
        manager.populate(moving: nil, isOnlyWindow: index == 0)
        return (manager, manager.followLaunchAgent(isSceneActive: { isActive }))
    }
    settle()
    for (manager, _) in opened {
        check(manager.tabs.isEmpty && Helper.questions == 0, "nothing is asked or opened meanwhile", manager)
    }
    return opened
}

@MainActor
func quit(_ windows: [(manager: TabManager, follows: AnyCancellable)]) {
    for (manager, follows) in windows {
        follows.cancel()
        manager.detachAllTabs()
    }
    AppWindows.managers = []
    settle()
}

@MainActor
func become(_ status: MacLaunchAgent.Status) {
    MacLaunchAgent.shared.status = status
    settle()
}

@MainActor
func run() {
    print("launch agent: the new helper kept two terminals")
    var windows = launch(held: [7, 9])
    var manager = windows[0].manager
    become(.enabled)
    check(sessions(manager) == [7, 9] && Helper.questions == 1, "both are back, and no new tab", manager)
    check(manager.tabs.map { $0.store.activations > 0 } == [true, true], "and connect", manager)
    check(HostSessionWatcher.shared.checks == 1, "devices are looked after again", manager)
    become(.enabled)
    become(.rebinding)
    become(.enabled)
    check(sessions(manager) == [7, 9], "once, however often it comes back", manager)
    quit(windows)

    print("launch agent: opened in the background")
    windows = launch(held: [7], isActive: false)
    manager = windows[0].manager
    become(.enabled)
    check(sessions(manager) == [7] && manager.tabs[0].store.activations == 0, "back, but not connected", manager)
    quit(windows)

    print("launch agent: it kept none")
    windows = launch(held: [])
    manager = windows[0].manager
    become(.enabled)
    check(sessions(manager) == [nil], "one new tab", manager)
    become(.rebinding)
    become(.enabled)
    check(sessions(manager) == [nil], "and no second one", manager)
    quit(windows)

    print("launch agent: it does not come back")
    for status in [MacLaunchAgent.Status.needsApproval, .failed("")] {
        windows = launch(held: [])
        manager = windows[0].manager
        become(status)
        check(sessions(manager) == [nil] && Helper.questions == 0, "one new tab, to say so on", manager)
        become(.enabled)
        check(sessions(manager) == [nil], "still one once it does", manager)
        quit(windows)
    }

    print("launch agent: two windows")
    windows = launch(windows: 2, held: [7, 9])
    become(.enabled)
    // Combine tells either of them first.
    let byCount = windows.map(\.manager).sorted { $0.tabs.count > $1.tabs.count }
    check(sessions(byCount[0]) == [7, 9], "the terminals are in one of them", byCount[0])
    check(sessions(byCount[1]) == [nil], "and the other has a new tab", byCount[1])
    quit(windows)
}

MainActor.assumeIsolated {
    run()
    print(failures == 0 ? "launch agent: all checks passed" : "launch agent: \(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}
