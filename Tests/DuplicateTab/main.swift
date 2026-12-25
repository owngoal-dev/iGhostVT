import Foundation

// Duplicate Tab (iGhostVT/Backend/Session/TabManager.swift), with the real TabManager: which shell the new tab asks
// for, and where it goes in.

var failures = 0

@MainActor
func check(_ passed: Bool, _ what: String) {
    failures += passed ? 0 : 1
    print("  \(passed ? "ok  " : "FAIL") \(what)")
}

@MainActor
func isFresh(_ tab: TerminalTab, from sessionID: UInt64?, in directory: String?, on hostID: String? = nil) -> Bool {
    tab.sessionID == nil && tab.inheritsDirectoryFrom == sessionID && tab.startDirectory == directory
        && tab.remoteHostID == hostID
}

@MainActor
func run() {
    let manager = TabManager()
    AppWindows.managers = [manager]
    let first = manager.openTab(attachingTo: 1)
    let remote = manager.openRemoteTab(attachingTo: 1, hostID: "studio")
    let last = manager.openTab(attachingTo: 3)
    first.currentDirectory = .init(path: "/tmp/first")
    remote.currentDirectory = .init(path: "/tmp/remote")
    last.currentDirectory = .init(path: "/tmp/last")

    print("duplicate tab: one behind the active tab")
    guard let local = manager.duplicate(first) else { return check(false, "a tab opens") }
    check(isFresh(local, from: 1, in: "/tmp/first"), "a new shell in that tab's directory, not in the active one's")
    check(manager.tabs.map(\.id) == [first, local, remote, last].map(\.id), "right after it")
    check(manager.activeTabID == local.id, "and it is the active tab")

    print("duplicate tab: one of another device")
    guard let away = manager.duplicate(remote) else { return check(false, "a tab opens") }
    check(isFresh(away, from: 1, in: "/tmp/remote", on: "studio"), "a new shell on that device, in its directory")
    check(manager.tabs.map(\.id) == [first, local, remote, away, last].map(\.id), "right after it")

    print("duplicate tab: one that never reached its shell")
    guard let blank = manager.duplicate(away) else { return check(false, "a tab opens") }
    check(isFresh(blank, from: nil, in: nil, on: "studio"), "a new shell on that device all the same")

    print("duplicate tab: one closed under its menu")
    manager.detach(blank)
    let tabs = manager.tabs.map(\.id)
    check(manager.duplicate(blank) == nil && manager.tabs.map(\.id) == tabs, "nothing opens")
}

MainActor.assumeIsolated {
    run()
    print(failures == 0 ? "duplicate tab: all checks passed" : "duplicate tab: \(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}
