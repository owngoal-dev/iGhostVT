import Foundation

/// Carrying a tab along its strip or out of it, and the phone's title swipe
/// (iGhostVT/Backend/Presentation/Rules/TabDragRules.swift).
func tabDragRulesTests() {
    chipLengthTests()
    targetIndexTests()
    makingRoomTests()
    outcomeTests()
    autoscrollTests()
    titleSwipeTests()
    sideStripTests()
}

private func chipLengthTests() {
    print("tab-drag: chip length")

    func length(_ available: CGFloat, _ count: Int) -> CGFloat {
        TabDragRules.chipLength(available: available, count: count, spacing: 4, minimum: 200)
    }
    check(length(700, 1), 700, "one tab takes the whole strip")
    check(length(700, 0), 700, "an empty strip does not divide by zero")
    check(length(608, 3), 200, "three tabs that just fit are at the minimum")
    check(length(607, 3), 200, "a point less keeps the minimum, and the strip scrolls")
    check(length(812, 2), 404, "two tabs share what the gap leaves")
    for available in stride(from: CGFloat(608), through: 1400, by: 0.37) {
        let total = length(available, 3) * 3 + 8
        guard total > available || available - total > 3.0 / 64 + 0.001 else { continue }
        check(total, available, "three chips fill \(available) without passing it")
    }
}

private func targetIndexTests() {
    print("tab-drag: target slot")

    func target(_ index: Int, _ offset: CGFloat, count: Int = 5) -> Int {
        TabDragRules.targetIndex(from: index, offset: offset, step: 100, count: count)
    }
    check(target(1, 0), 1, "a chip that has not moved keeps its slot")
    check(target(1, 49), 1, "less than half a chip keeps the slot")
    check(target(1, 51), 2, "past half a chip takes the next slot")
    check(target(1, -51), 0, "and the one before")
    check(target(1, 260), 4, "a fast drag passes several slots at once")
    check(target(1, 9000), 4, "past the end is the last slot")
    check(target(3, -9000), 0, "before the start is the first slot")
    check(target(0, .greatestFiniteMagnitude), 4, "a number no Int holds is still the last slot")
    check(target(0, 300, count: 1), 0, "a lone tab has nowhere to go")
    check(
        TabDragRules.targetIndex(from: 2, offset: 50, step: 0, count: 5),
        2,
        "a strip with no size yet moves nothing",
    )
}

private func makingRoomTests() {
    print("tab-drag: making room")

    func slots(carrying source: Int, over target: Int) -> [Int] {
        (0 ..< 5).map { TabDragRules.slot(of: $0, whileCarrying: source, over: target) }
    }
    check(slots(carrying: 1, over: 1), [0, 1, 2, 3, 4], "over its own slot nobody moves")
    check(slots(carrying: 1, over: 3), [0, 3, 1, 2, 4], "carried on, those passed step back")
    check(slots(carrying: 3, over: 0), [1, 2, 3, 0, 4], "carried back, those passed step on")
    for source in 0 ..< 5 {
        for target in 0 ..< 5 {
            // What the list shows during the drag is what `TabManager.moveTab` makes of it on release.
            var moved = Array(0 ..< 5)
            moved.insert(moved.remove(at: source), at: target)
            let shown = (0 ..< 5).sorted { slots(carrying: source, over: target)[$0] < slots(
                carrying: source,
                over: target,
            )[$1] }
            check(shown, moved, "\(source) over \(target) shows the order release leaves")
        }
    }
}

private func outcomeTests() {
    print("tab-drag: outcome")

    func outcome(
        _ target: Int,
        cross: CGFloat = 0,
        overOther: Bool = false,
        canMove: Bool = true,
    ) -> TabDragRules.Outcome {
        TabDragRules.outcome(
            target: target,
            from: 2,
            crossDistance: cross,
            isOverOtherWindow: overOther,
            canMove: canMove,
        )
    }
    check(outcome(2), .stay, "let go over its own slot")
    check(outcome(4), .reorder(4), "let go over another slot")
    check(outcome(4, cross: 40), .reorder(4), "40 points off the strip is still on it")
    check(outcome(4, cross: 41), .newWindow, "further down opens a window")
    check(outcome(2, cross: -41), .newWindow, "and so does further up")
    check(outcome(2, cross: 60, canMove: false), .stay, "a phone has no other window to open")
    check(outcome(0, cross: 60, canMove: false), .reorder(0), "a tab that cannot move still reorders")
    check(outcome(4, cross: 200, overOther: true), .joinWindow, "another window under the finger wins")
    check(outcome(2, overOther: true, canMove: false), .joinWindow, "a window's only tab can join another")
}

private func autoscrollTests() {
    print("tab-drag: autoscroll")

    func speed(_ position: CGFloat, length: CGFloat = 600) -> CGFloat {
        TabDragRules.autoscrollSpeed(at: position, length: length)
    }
    check(speed(300), 0, "the middle of the strip rests")
    check(speed(44), 0, "the zone starts from nothing")
    check(speed(22), -300, "half into the zone scrolls at half speed, back")
    check(speed(578), 300, "and on, at the other end")
    check(speed(-500), -600, "past the start is full speed, no more")
    check(speed(5000), 600, "and past the end")
    check(speed(50, length: 100), 0, "a short strip keeps a middle that rests")
    check(speed(0, length: 0), 0, "a strip with no size does not scroll")
}

private func titleSwipeTests() {
    print("tab-drag: title swipe")

    func offset(_ translation: CGFloat, _ hasNeighbor: Bool) -> CGFloat {
        TabDragRules.titleOffset(translation: translation, width: 200, hasNeighbor: hasNeighbor)
    }
    check(offset(80, true), 80, "with a tab that way the title follows the finger")
    check(offset(50, false), 25, "with none it gives half at a quarter of the width")
    check(offset(-50, false), -25, "the same the other way")
    check(offset(5000, false) < 50, true, "and never reaches a quarter")
    check(TabDragRules.titleOffset(translation: 0, width: 0, hasNeighbor: false), 0, "no width, no division by zero")

    func commits(_ translation: CGFloat, _ predicted: CGFloat, _ hasNeighbor: Bool = true) -> Bool {
        TabDragRules.commitsTitleSwipe(
            translation: translation,
            predicted: predicted,
            width: 300,
            hasNeighbor: hasNeighbor,
        )
    }
    check(commits(101, 101), true, "past a third switches")
    check(commits(-101, -101), true, "either way")
    check(commits(99, 99), false, "short of it springs back")
    check(commits(30, 151), true, "a flick that would pass half switches")
    check(commits(30, 149), false, "a slow one does not")
    check(commits(30, -400), false, "nor one flicked back the way it came")
    check(commits(101, 400, false), false, "past the first or last tab nothing switches")
}

private func sideStripTests() {
    print("side-strip: what fits")

    func plan(_ length: CGFloat) -> SideStripRules.Plan {
        SideStripRules.plan(length: length, buttonSide: 40, gap: 8, oneTab: 68)
    }
    check(plan(544), .init(leadingButtons: 2, tabsLength: 400), "an unfolded Duo has room for everything")
    check(plan(328), .init(leadingButtons: 2, tabsLength: 184), "so has a large phone on its side")
    check(plan(212), .init(leadingButtons: 2, tabsLength: 68), "down to one whole tab")
    check(plan(211), .init(leadingButtons: 1, tabsLength: 115), "then + goes, for the tabs' sake")
    check(plan(163), .init(leadingButtons: 0, tabsLength: 115), "then the sidebar button")
    check(plan(115), .init(leadingButtons: 1, tabsLength: nil), "with no whole tab left, a button takes the room")
    check(plan(68), .init(leadingButtons: 0, tabsLength: nil), "over a keyboard on a phone only \u{22EF} is left")
    check(plan(-20), .init(leadingButtons: 0, tabsLength: nil), "and it is left with no room at all")
}
