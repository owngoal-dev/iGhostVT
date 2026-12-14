import Foundation

// A remote link after the network changed under it
// (iGhostVT/Backend/Transport/LinkDoubt.swift): when it dials a replacement,
// when it gives the old connection up, and that a connection the host still
// answers on is never given up for a path change alone.

var failures: [String] = []

func check<Value: Equatable>(_ actual: Value, _ expected: Value, _ description: String) {
    if actual == expected {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description): \(actual) != \(expected)")
        failures.append(description)
    }
}

/// Asked at 100 s, half a second of patience, five seconds to answer.
let doubt = LinkDoubt(since: 100, patience: 0.5, replyLimit: 5)

func verdict(
    at now: TimeInterval,
    heard: TimeInterval = 90,
    listening: TimeInterval = 0,
    routeLost: Bool = false,
    heldUp: Bool = false,
    _ replacement: LinkDoubt.Replacement = .none,
) -> LinkDoubt.Verdict {
    doubt.verdict(
        now: now,
        heard: heard,
        listening: listening,
        routeLost: routeLost,
        answerHeldUp: heldUp,
        replacement: replacement,
    )
}

print("link-doubt: patience")
check(LinkDoubt.patience(roundTrip: nil, replyLimit: 5), 1, "no round trip measured yet: a second")
check(LinkDoubt.patience(roundTrip: 0.01, replyLimit: 5), 0.5, "a LAN still gets half a second")
check(LinkDoubt.patience(roundTrip: 0.375, replyLimit: 5), 1.5, "a slow relay: four round trips")
check(LinkDoubt.patience(roundTrip: 3, replyLimit: 5), 2.5, "never past half the reply limit")

print("link-doubt: a connection that still works")
check(
    verdict(at: 100.2),
    LinkDoubt.Verdict(nextLook: 100.5),
    "just asked: nothing to do, look again when patience runs out",
)
check(
    verdict(at: 100.5, heard: 100.25),
    LinkDoubt.Verdict(nextLook: 100.75),
    "a byte after asking: silence counts from it, and no reply limit",
)
check(
    verdict(at: 100.45, heard: 99.0),
    LinkDoubt.Verdict(nextLook: 100.5),
    "silence before asking does not count: an idle link is not suspect",
)
check(
    verdict(at: 100.5, heard: 100.25, .ready),
    LinkDoubt.Verdict(nextLook: 100.75),
    "a replacement ready first does not take over from a connection that answers",
)
for now in stride(from: 100.0, through: 104.9, by: 0.1) {
    let flowing = verdict(at: now, heard: now - 0.01, .ready)
    if flowing.isLost || flowing.dialsReplacement {
        check(flowing, LinkDoubt.Verdict(), "output still flowing at \(now): kept")
    }
}
check(
    verdict(at: 106, heard: 105.99, .ready).isLost,
    false,
    "output flowing past the reply limit: kept, the limit is for nothing at all",
)

print("link-doubt: a connection that went silent")
check(
    verdict(at: 100.5),
    LinkDoubt.Verdict(dialsReplacement: true, nextLook: 105),
    "silent past patience: dial a replacement, give up at the reply limit",
)
check(
    verdict(at: 100.7, .dialling),
    LinkDoubt.Verdict(nextLook: 105),
    "replacement under way: wait for it",
)
check(
    verdict(at: 100.9, .ready),
    LinkDoubt.Verdict(isLost: true),
    "replacement ready and the old one still silent: move",
)
check(
    verdict(at: 100.3, .ready),
    LinkDoubt.Verdict(nextLook: 100.5),
    "replacement ready before patience ran out: the old one keeps its chance",
)
check(
    verdict(at: 101, heard: 100.25, .ready),
    LinkDoubt.Verdict(isLost: true),
    "a byte after asking, then silence past patience: move",
)
check(
    verdict(at: 105, .unavailable),
    LinkDoubt.Verdict(isLost: true),
    "no replacement possible: given up at the reply limit, as before",
)
check(
    verdict(at: 104.9, .unavailable),
    LinkDoubt.Verdict(nextLook: 105),
    "no replacement possible: not before the reply limit",
)
check(
    verdict(at: 110, heard: 100.25, .unavailable),
    LinkDoubt.Verdict(),
    "heard after asking and no replacement: the reply limit does not apply",
)

print("link-doubt: the route went away")
check(
    verdict(at: 100, routeLost: true),
    LinkDoubt.Verdict(dialsReplacement: true, nextLook: 100.5),
    "route lost: dial at once",
)
check(
    verdict(at: 100.125, heard: 100.0625, routeLost: true, .ready),
    LinkDoubt.Verdict(isLost: true),
    "route lost and a replacement ready: move, whatever was still buffered",
)
check(
    verdict(at: 100.125, heard: 100.0625, routeLost: false, .ready),
    LinkDoubt.Verdict(nextLook: 100.5625),
    "the route came back: the old connection gets its patience again",
)

print("link-doubt: an answer held up (reading paused, or the question queued behind an upload)")
check(
    verdict(at: 102, heldUp: true),
    LinkDoubt.Verdict(nextLook: 105),
    "reading paused: silence is ours, nothing dialled",
)
check(
    verdict(at: 102, heldUp: true, .ready),
    LinkDoubt.Verdict(nextLook: 105),
    "reading paused: a ready replacement does not take over",
)
check(
    verdict(at: 105, heldUp: true, .ready),
    LinkDoubt.Verdict(isLost: true),
    "reading paused: the reply limit still applies, as before",
)
check(
    verdict(at: 102, routeLost: true, heldUp: true, .ready).isLost,
    true,
    "reading paused but the route is gone: move",
)
check(
    verdict(at: 102.25, listening: 102, .ready),
    LinkDoubt.Verdict(nextLook: 102.5),
    "reading resumed, or the question went out: silence counts from then",
)
check(
    verdict(at: 102.5, listening: 102, .ready),
    LinkDoubt.Verdict(isLost: true),
    "and patience after it, a ready replacement takes over",
)

if failures.isEmpty {
    print("link-doubt: all passed")
} else {
    print("link-doubt: \(failures.count) failed")
    exit(1)
}
