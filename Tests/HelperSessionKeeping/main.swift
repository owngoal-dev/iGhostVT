import Foundation

// Whether a Mac update keeps the helper it finds running, with its sessions,
// or registers it again and ends them
// (iGhostVT/Backend/Mac/HelperSessionKeeping.swift). The helper is played by
// a script of answers.

enum XPCDaemonTransport {
    enum HelperReload {
        case underWay
        case notNeeded
        case busy
    }
}

enum AppLog {
    enum Category { case app }
    static func info(_: Category, _: @autoclosure () -> String) {}
    static func warning(_: Category, _: @autoclosure () -> String) {}
}

var failures: [String] = []

/// `counts` answers one question each, nil for one that times out; the last
/// stands for every question after it.
@MainActor
func check(
    counts: [Int?],
    reloads: [XPCDaemonTransport.HelperReload?],
    keeps: Bool,
    _ description: String,
) async {
    var counts = counts
    var reloads = reloads
    let keeping = HelperSessionKeeping(
        heldSessionCount: { counts.count > 1 ? counts.removeFirst() : counts[0] },
        reloadHelpers: { reloads.count > 1 ? reloads.removeFirst() : reloads[0] },
    )
    if await keeping.helperKeptItsSessions() == keeps {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description)")
        failures.append(description)
    }
}

print("helper sessions: across a Mac update")
await check(counts: [2], reloads: [.underWay, .notNeeded], keeps: true, "sessions are kept across a reload")
await check(
    counts: [nil, 2],
    reloads: [.underWay, .notNeeded],
    keeps: true,
    "a helper that misses the first question keeps its sessions",
)
await check(
    counts: [2, 2, nil, 2],
    reloads: [.underWay, .notNeeded],
    keeps: true,
    "and so does one that misses the question after the reload",
)
await check(counts: [0], reloads: [.notNeeded], keeps: false, "a helper with no sessions is registered again")
await check(counts: [2], reloads: [nil], keeps: false, "and so is one that cannot reload")
await check(counts: [2, 2, 0], reloads: [.underWay, .notNeeded], keeps: false, "or that came back with none of them")

if failures.isEmpty {
    print("\nhelper sessions: all checks passed")
    exit(0)
}

print("\nhelper sessions: \(failures.count) FAILURE(S)")
failures.forEach { print("  - \($0)") }
exit(1)
