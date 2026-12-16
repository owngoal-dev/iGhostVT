import Foundation

// A remote link after the network changed under it
// (iGhostVT/Backend/Transport/LinkDoubt.swift): when it dials a replacement,
// when it gives the old connection up, and that a connection whose route is
// still up is given up no sooner than before — only once nothing at all came
// back within the reply limit.

var failures: [String] = []

func check<Value: Equatable>(_ actual: Value, _ expected: Value, _ description: String) {
    if actual == expected {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description): \(actual) != \(expected)")
        failures.append(description)
    }
}

/// Asked at 100 s, five seconds to answer.
let doubt = LinkDoubt(since: 100, replyLimit: 5)

func verdict(
    at now: TimeInterval,
    heard: TimeInterval = 90,
    routeLost: Bool = false,
    _ replacement: LinkDoubt.Replacement = .none,
) -> LinkDoubt.Verdict {
    doubt.verdict(now: now, heard: heard, routeLost: routeLost, replacement: replacement)
}

print("link-doubt: the route is still up")
check(
    verdict(at: 100.25),
    LinkDoubt.Verdict(nextLook: 102.5),
    "just asked: nothing to do until halfway to the reply limit",
)
check(
    verdict(at: 102.5),
    LinkDoubt.Verdict(dialsReplacement: true, nextLook: 105),
    "nothing back by then: dial a replacement",
)
check(verdict(at: 103, .dialling), LinkDoubt.Verdict(nextLook: 105), "while it dials: wait")
check(
    verdict(at: 104.75, .ready),
    LinkDoubt.Verdict(nextLook: 105),
    "a replacement through does not take over before the reply limit",
)
check(
    verdict(at: 105, .ready),
    LinkDoubt.Verdict(isLost: true),
    "nothing back at the reply limit: given up, onto the replacement",
)
check(
    verdict(at: 105, .dialling),
    LinkDoubt.Verdict(isLost: true),
    "or onto one still dialling",
)
check(verdict(at: 102.5, .unavailable), LinkDoubt.Verdict(nextLook: 105), "no replacement to be had: wait")
check(verdict(at: 105, .unavailable), LinkDoubt.Verdict(isLost: true), "and give up at the reply limit, as before")

print("link-doubt: the host is heard after asking")
check(verdict(at: 101, heard: 100.25), LinkDoubt.Verdict(), "kept, nothing more to look at")
check(verdict(at: 104.75, heard: 100.25, .ready), LinkDoubt.Verdict(), "a ready replacement does not take over")
check(verdict(at: 109, heard: 100.25), LinkDoubt.Verdict(), "and no reply limit, as before")
check(
    verdict(at: 104.75, heard: 99),
    LinkDoubt.Verdict(dialsReplacement: true, nextLook: 105),
    "heard only before asking: still unanswered",
)

print("link-doubt: the connection's route is gone")
check(
    verdict(at: 100.25, routeLost: true),
    LinkDoubt.Verdict(dialsReplacement: true, nextLook: 105),
    "dial a replacement at once",
)
check(
    verdict(at: 100.5, heard: 100.25, routeLost: true),
    LinkDoubt.Verdict(dialsReplacement: true),
    "even if bytes arrived after asking",
)
check(verdict(at: 100.5, routeLost: true, .dialling), LinkDoubt.Verdict(nextLook: 105), "while it dials: wait")
check(
    verdict(at: 100.5, heard: 100.25, routeLost: true, .ready),
    LinkDoubt.Verdict(isLost: true),
    "once it is through: move to it at once",
)
check(
    verdict(at: 100.5, routeLost: true, .unavailable),
    LinkDoubt.Verdict(nextLook: 105),
    "no replacement to be had: the reply limit decides, as before",
)
check(
    verdict(at: 100.5, heard: 100.25, routeLost: true, .unavailable),
    LinkDoubt.Verdict(),
    "heard and no replacement: kept, as before",
)
check(
    verdict(at: 101, .ready),
    LinkDoubt.Verdict(nextLook: 105),
    "the route came back before the move: the reply limit decides again",
)

if failures.isEmpty {
    print("link-doubt: all passed")
} else {
    print("link-doubt: \(failures.count) failed")
    exit(1)
}
