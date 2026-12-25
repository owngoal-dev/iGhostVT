import Foundation

/// From when on a key answers an alert that came up while somebody was typing.
func alertReadingTests() {
    print("interface-rules: keys before an alert can have been read")
    let shownAt = 5000.0

    func isOver(_ delay: Double, late: Double = 0, isUnasked: Bool = true) -> Bool {
        AlertReading.isOver(
            for: shownAt + delay,
            now: shownAt + delay + late,
            shownAt: shownAt,
            isUnasked: isUnasked,
        )
    }

    for delay in [-0.1, 0, 0.06, 0.16, 0.49] {
        check(isOver(delay), false, "a program asked, a key after \(delay) s is no answer")
        check(isOver(delay, isUnasked: false), true, "the person asked, one after \(delay) s is")
    }
    check(isOver(0.5), true, "after half a second it is one")
    for late in [0.9, 2, 600] {
        check(isOver(0.05, late: late), false, "an early one is none either if the app comes to it \(late) s late")
        check(isOver(-3, late: late), false, "nor is one from before the alert")
    }
    check(isOver(0.6, late: 2), true, "one in time is an answer, however late")

    // What is left at 0, is ahead, or counts in ticks of a 24 MHz clock.
    for stamp in [0, shownAt + 100, shownAt * 0.024] {
        func isOver(at now: Double) -> Bool {
            AlertReading.isOver(for: stamp, now: shownAt + now, shownAt: shownAt, isUnasked: true)
        }
        check(isOver(at: 0.1), false, "a key that says \(stamp) s is too early when it comes too early")
        check(isOver(at: 0.6), true, "and answers after that")
    }
    check(
        AlertReading.isOver(for: 0, now: 30.6, shownAt: 30, isUnasked: true),
        true,
        "one without a time answers right after a restart, too",
    )
    check(
        AlertReading.isOver(for: shownAt, now: shownAt, shownAt: .infinity, isUnasked: true),
        false,
        "nothing is an answer before the alert is there",
    )
}
