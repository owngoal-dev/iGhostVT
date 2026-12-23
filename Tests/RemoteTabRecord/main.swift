import Foundation

// The remote tabs the person has open (iGhostVT/Backend/Remote/RemoteTabRecord.swift):
// what is on disk after each change, since the app may be gone the moment
// after, and what the next window brings back.

typealias Entry = RemoteTabRecord.Entry
typealias Tab = (hostID: String?, sessionID: UInt64?, isActive: Bool)

var failures: [String] = []

func check<Value: Equatable>(_ actual: Value, _ expected: Value, _ description: String) {
    if actual == expected {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description): \(actual) != \(expected)")
        failures.append(description)
    }
}

/// "A1 B2*": session 1 on host A, and session 2 on B in front.
func window(_ tabs: String) -> RemoteTabRecord {
    RemoteTabRecord(tabs: tabs.split(separator: " ").map { tab -> Tab in
        (String(tab.prefix(1)), UInt64(tab.dropFirst().filter(\.isNumber)), tab.hasSuffix("*"))
    })
}

func text(_ record: RemoteTabRecord) -> String {
    record.entries.enumerated()
        .map { "\($1.hostID)\($1.sessionID)\($0 == record.activeIndex ? "*" : "")" }
        .joined(separator: " ")
}

let paired: Set<String> = ["A", "B"]

extension RemoteTabBook {
    /// A run that began with nothing to bring back and has these windows open.
    static func running(_ windows: String...) -> RemoteTabBook {
        var book = RemoteTabBook(lastRun: RemoteTabRecord())
        book.show(windows)
        return book
    }

    mutating func show(_ windows: [String]) {
        update(windows: windows.map(window), pairedHostIDs: paired)
    }

    mutating func claimed(besides windows: String...) -> String {
        text(claim(besides: windows.map(window), pairedHostIDs: paired))
    }
}

print("remote-tab-record: one window's tabs")
check(
    text(RemoteTabRecord(tabs: [(nil, 7, false), ("A", 1, false), ("A", nil, true), ("B", 2, false)])),
    "A1 B2",
    "a local tab, or one with no session yet, does not keep the others from being recorded",
)

print("remote-tab-record: the app going away")
var book = RemoteTabBook.running("A1 B2* A3")
check(text(book.record), "A1 B2* A3", "open tabs are on record while the app runs")
book.windowLeft(with: window("A1 B2* A3"))
book.show([""])
check(text(book.record), "A1 B2* A3", "a window gone before the last save takes nothing with it")
book.show([])
check(text(book.record), "A1 B2* A3", "nor does a save with no window left")
check(book.claimed(), "A1 B2* A3", "the next window gets them back, in order, the same one in front")

var quitting = RemoteTabBook.running("A1*", "B2*")
quitting.windowLeft(with: window("B2*"))
quitting.windowLeft(with: window("A1*"))
quitting.show([])
check(text(quitting.record), "A1* B2", "windows leave in any order, and the front one's tab stays in front")

var late = RemoteTabBook.running("A1*")
late.windowLeft(with: window("A1 B2*"))
check(text(late.record), "A1* B2", "a tab opened just before its window went is kept")

print("remote-tab-record: launching")
var launch = RemoteTabBook(lastRun: window("A1 C9 B2*"))
check(text(launch.record), "A1 C9 B2*", "the last run's tabs stay on record until a window takes them")
launch.show([""])
check(text(launch.record), "A1 B2*", "even when saved first; a device no longer paired drops out")
check(launch.claimed(), "A1 B2*", "the launch window takes them all")
check(launch.claimed(besides: "A1 B2*"), "", "a second window gets none of them")
launch.show(["A1 B2*"])
check(text(launch.record), "A1 B2*", "and they are on record as that window's")

print("remote-tab-record: several windows")
var windows = RemoteTabBook.running("A1*", "B2* B3")
check(text(windows.record), "A1* B2 B3", "every window's tabs, the front window's first")
windows.windowLeft(with: window("B2* B3"))
windows.show(["A1* A4"])
check(text(windows.record), "A1* A4 B2 B3", "one window gone, the other's changes keep its tabs")
check(windows.claimed(besides: "A1* A4"), "B2 B3", "a new window gets the gone one's tabs, not the open one's")
windows.show(["B2* B3", "A1* A4"])
check(text(windows.record), "B2* B3 A1 A4", "nothing is on record twice")
windows.show(["B2* B3 A1", "A4*"])
check(text(windows.record), "B2* B3 A1 A4", "a tab moved to another window is still there once")

print("remote-tab-record: closing")
var closing = RemoteTabBook.running("A1 B2* A3")
closing.show(["A1* A3"])
check(text(closing.record), "A1* A3", "a tab closed, or whose session ended, leaves the record")
closing.show([""])
check(text(closing.record), "", "and so do all of them")
var reopened = RemoteTabBook.running("A1*")
reopened.windowLeft(with: window("A1*"))
reopened.show(["B2 A1*"])
reopened.show(["B2*"])
check(text(reopened.record), "B2*", "a waiting tab opened by hand and closed does not come back")
var unpaired = RemoteTabBook.running("A1 B2*")
unpaired.windowLeft(with: window("A1 B2*"))
unpaired.update(windows: [], pairedHostIDs: ["A"])
check(text(unpaired.record), "A1", "a waiting tab goes with its device's pairing")

print("remote-tab-record: on disk")
let stored = Data(#"{"entries":[{"hostID":"A","sessionID":1},{"hostID":"B","sessionID":2}],"activeIndex":1}"#.utf8)
check(try? JSONDecoder().decode(RemoteTabRecord.self, from: stored), window("A1 B2*"), "reads what 1.7.4 wrote")
check(
    try? JSONDecoder().decode(RemoteTabRecord.self, from: JSONEncoder().encode(window("A1 B2"))),
    window("A1 B2"),
    "and its own, with no tab in front",
)

if failures.isEmpty {
    print("remote-tab-record: all passed")
} else {
    print("remote-tab-record: \(failures.count) failed")
    exit(1)
}
