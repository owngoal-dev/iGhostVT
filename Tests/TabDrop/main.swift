import Foundation

// Tab drags between windows (iGhostVT/Backend/Session/TabDrop.swift): what
// a tab list does with a tab let go on it, and where a joining one goes in.

final class Window {}

var failures: [String] = []

func check<Value: Equatable>(_ actual: Value, _ expected: Value, _ description: String) {
    if actual == expected {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description): \(actual) != \(expected)")
        failures.append(description)
    }
}

print("tab-drop: outcome")
let here = Window()
let elsewhere = Window()
check(TabDrop(from: here, to: here, canChangeWindows: true), .reorder, "a window's own tab is reordered")
check(
    TabDrop(from: here, to: here, canChangeWindows: false),
    .reorder,
    "a tab with no session yet still reorders in its window",
)
check(TabDrop(from: elsewhere, to: here, canChangeWindows: true), .join, "another window's tab joins")
check(
    TabDrop(from: elsewhere, to: here, canChangeWindows: false),
    .refuse,
    "another window's tab with nothing to attach to is refused",
)
check(TabDrop(from: nil, to: here, canChangeWindows: false), .refuse, "a tab closed under the drag is refused")
check(TabDrop(from: nil, to: here, canChangeWindows: true), .refuse, "no window, no move")

print("tab-drop: slot")

struct Tab {
    let name: String
    let host: String?
}

func joined(_ tab: Tab, on neighbor: String?, in tabs: [Tab], grouped: Bool = false) -> [String] {
    var tabs = tabs
    tabs.insert(tab, at: TabDrop.slot(of: neighbor, in: tabs.map(\.name)))
    return (grouped ? TabGrouping.arranged(tabs, hostID: \.host, hostOrder: ["A", "B"]) : tabs).map(\.name)
}

let tabs = [
    Tab(name: "l1", host: nil),
    Tab(name: "a1", host: "A"),
    Tab(name: "a2", host: "A"),
    Tab(name: "b1", host: "B"),
]
let new = Tab(name: "new", host: "A")
check(joined(new, on: "a1", in: tabs), ["l1", "new", "a1", "a2", "b1"], "a tab takes the slot it is let go on")
check(joined(new, on: "l1", in: tabs), ["new", "l1", "a1", "a2", "b1"], "the first slot is one of them")
check(joined(new, on: nil, in: tabs), ["l1", "a1", "a2", "b1", "new"], "off every slot, it goes last")
check(joined(new, on: "gone", in: tabs), ["l1", "a1", "a2", "b1", "new"], "a slot closed meanwhile is no slot")
check(joined(new, on: "x", in: []), ["new"], "an empty window takes it")
check(
    joined(new, on: "a2", in: tabs, grouped: true),
    ["l1", "a1", "new", "a2", "b1"],
    "grouped, a slot among its device's tabs is kept",
)
check(
    joined(new, on: "l1", in: tabs, grouped: true),
    ["l1", "new", "a1", "a2", "b1"],
    "grouped, a slot before its device's group puts it first there",
)
check(
    joined(new, on: "b1", in: tabs, grouped: true),
    ["l1", "a1", "a2", "new", "b1"],
    "grouped, a slot after its device's group puts it last there",
)

if failures.isEmpty {
    print("tab-drop: all passed")
} else {
    print("tab-drop: \(failures.count) failed")
    exit(1)
}
