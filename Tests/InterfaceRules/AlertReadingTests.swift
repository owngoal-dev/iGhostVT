import Foundation

/// From when on a key answers an alert that came up while somebody was typing.
func alertReadingTests() {
    print("interface-rules: keys before an alert can have been read")
    let shownAt = 100.0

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
    check(isOver(0.1, late: 0.9), false, "nor is an early one that the app comes to late")
    check(isOver(-1000, late: 1001.6), true, "a key with a time of its own answers in the end")
    check(
        AlertReading.isOver(for: shownAt, now: shownAt, shownAt: .infinity, isUnasked: true),
        false,
        "nothing is an answer before the alert is there",
    )
}
