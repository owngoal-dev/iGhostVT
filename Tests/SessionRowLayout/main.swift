import CoreGraphics
import Foundation

// Live Activity session row width allocation
// (iGhostVTWidgets/SessionRowMetrics.swift): 8pt minimum gap, elastic
// 65% / 35% share, and the narrow-width fallback below 48pt.

var failures: [String] = []

func check(_ condition: Bool, _ description: String) {
    if condition {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description)")
        failures.append(description)
    }
}

func checkEqual<Value: Equatable>(_ actual: Value, _ expected: Value, _ description: String) {
    if actual == expected {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description): \(actual) != \(expected)")
        failures.append(description)
    }
}

func checkNear(_ actual: CGFloat, _ expected: CGFloat, _ description: String, tolerance: CGFloat = 1e-6) {
    if abs(actual - expected) <= tolerance {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description): \(actual) != \(expected)")
        failures.append(description)
    }
}

print("session-row-layout: empty directory")
do {
    let nilDir = SessionRowMetrics.allocate(rowWidth: 312, titleIdealWidth: 260, directoryIdealWidth: nil)
    checkEqual(nilDir.showsDirectory, false, "nil directory hides directory")
    checkNear(nilDir.titleWidth, 296, "nil directory gives title full W - 16")
    checkNear(nilDir.directoryWidth, 0, "nil directory allocates zero directory width")

    let zeroDir = SessionRowMetrics.allocate(rowWidth: 312, titleIdealWidth: 120, directoryIdealWidth: 0)
    checkEqual(zeroDir.showsDirectory, false, "zero-width directory hides directory")
    checkNear(zeroDir.titleWidth, 296, "zero-width directory gives title full W - 16")

    let tinyRow = SessionRowMetrics.allocate(rowWidth: 10, titleIdealWidth: 50, directoryIdealWidth: nil)
    checkNear(tinyRow.titleWidth, 0, "tiny row clamps title width to zero")
}

print("session-row-layout: both fit and exact 8pt gap boundary")
do {
    // W = 312 -> dot 8 + gap 8 + gap 8 = 24 fixed -> available = 288.
    let roomy = SessionRowMetrics.allocate(rowWidth: 312, titleIdealWidth: 100, directoryIdealWidth: 60)
    checkEqual(roomy.showsDirectory, true, "roomy row shows directory")
    checkNear(roomy.titleWidth, 100, "roomy row keeps title ideal width")
    checkNear(roomy.directoryWidth, 60, "roomy row keeps directory ideal width")

    // Exact 8pt gap boundary: 200 + 88 == 288.
    // The old HStack + Spacer layout consumed 24pt between title and directory
    // (only 272pt available), which would have truncated here.
    let exactBoundary = SessionRowMetrics.allocate(rowWidth: 312, titleIdealWidth: 200, directoryIdealWidth: 88)
    checkEqual(exactBoundary.showsDirectory, true, "exact 8pt gap boundary shows directory")
    checkNear(exactBoundary.titleWidth, 200, "exact 8pt gap boundary fits title whole")
    checkNear(exactBoundary.directoryWidth, 88, "exact 8pt gap boundary fits directory whole")
    let gap = 312 - SessionRowMetrics.dotWidth - SessionRowMetrics.gap
        - exactBoundary.titleWidth - exactBoundary.directoryWidth
    checkNear(gap, 8, "exact 8pt gap boundary leaves 8pt between title and directory")

    // Reclaimed 16pt check: 200 + 80 = 280 fits with 16pt gap (old layout needed 24pt).
    let reclaimed = SessionRowMetrics.allocate(rowWidth: 312, titleIdealWidth: 200, directoryIdealWidth: 80)
    checkNear(reclaimed.titleWidth, 200, "reclaimed 16pt fits title whole")
    checkNear(reclaimed.directoryWidth, 80, "reclaimed 16pt fits directory whole")
}

print("session-row-layout: elastic 65% / 35% allocation")
do {
    // W = 312 -> available = 288, titleCap = 187.2, dirCap = 100.8.

    // Long title + medium directory (dir <= 35%): directory fits whole, title gets > 65%.
    let longTitle = SessionRowMetrics.allocate(rowWidth: 312, titleIdealWidth: 260, directoryIdealWidth: 56)
    checkEqual(longTitle.showsDirectory, true, "long title + medium dir keeps directory")
    checkNear(longTitle.directoryWidth, 56, "medium dir <= 35% fits completely")
    checkNear(longTitle.titleWidth, 232, "long title gets remaining 288 - 56 = 232 (> 65%)")

    // Short title + very long directory (title <= 65%): title fits whole, directory gets > 35%.
    let longDir = SessionRowMetrics.allocate(rowWidth: 312, titleIdealWidth: 40, directoryIdealWidth: 280)
    checkEqual(longDir.showsDirectory, true, "short title + very long dir keeps directory")
    checkNear(longDir.titleWidth, 40, "short title <= 65% fits completely")
    checkNear(longDir.directoryWidth, 248, "very long dir gets remaining 288 - 40 = 248 (> 35%)")

    // Both overflow their shares: exact 65% / 35% split.
    let bothOverflow = SessionRowMetrics.allocate(rowWidth: 312, titleIdealWidth: 250, directoryIdealWidth: 140)
    checkEqual(bothOverflow.showsDirectory, true, "both overflow keeps directory at lock screen width")
    checkNear(bothOverflow.titleWidth, 288 * 0.65, "both overflow gives title exact 65% (187.2)")
    checkNear(bothOverflow.directoryWidth, 288 * 0.35, "both overflow gives directory exact 35% (100.8)")
    checkNear(bothOverflow.titleWidth + bothOverflow.directoryWidth, 288, "both overflow fills available width")
}

print("session-row-layout: narrow-width fallback (< 48pt)")
do {
    // W = 148 -> available = 124, titleCap = 80.6, dirCap = 43.4 (< 48).

    // Overflowing directory < 48pt -> hide directory, title gets full W - 16 = 132.
    let narrowOverflow = SessionRowMetrics.allocate(rowWidth: 148, titleIdealWidth: 220, directoryIdealWidth: 140)
    checkEqual(narrowOverflow.showsDirectory, false, "narrow overflowing dir (43.4 < 48) is hidden")
    checkNear(narrowOverflow.directoryWidth, 0, "hidden narrow dir allocates zero width")
    checkNear(narrowOverflow.titleWidth, 132, "hidden narrow dir returns full W - 16 (132) to title")

    // Short title, overflowing dir gets available - titleIdeal = 124 - 76.5 = 47.5 < 48 -> hidden.
    let justUnder48 = SessionRowMetrics.allocate(rowWidth: 148, titleIdealWidth: 76.5, directoryIdealWidth: 100)
    checkEqual(justUnder48.showsDirectory, false, "overflowing dir at 47.5pt (< 48) is hidden")
    checkNear(justUnder48.titleWidth, 132, "overflowing dir at 47.5pt gives title full W - 16")

    // Exact 48pt boundary: overflowing dir gets 124 - 76 = 48.0 -> KEPT!
    let exact48 = SessionRowMetrics.allocate(rowWidth: 148, titleIdealWidth: 76, directoryIdealWidth: 100)
    checkEqual(exact48.showsDirectory, true, "overflowing dir at exact 48pt is kept")
    checkNear(exact48.titleWidth, 76, "exact 48pt boundary keeps title at 76pt")
    checkNear(exact48.directoryWidth, 48, "exact 48pt boundary gives directory 48pt")

    // Short fitting directory (< 48pt ideal, e.g. "~" = 8pt) -> KEPT even at narrow width!
    let shortFitting = SessionRowMetrics.allocate(rowWidth: 148, titleIdealWidth: 220, directoryIdealWidth: 8)
    checkEqual(shortFitting.showsDirectory, true, "short fitting dir (~ = 8pt < 48) is kept")
    checkNear(shortFitting.directoryWidth, 8, "short fitting dir keeps its 8pt width")
    checkNear(shortFitting.titleWidth, 116, "title gets remaining 124 - 8 = 116pt beside short dir")

    // Short fitting directory ("app" = 24pt < 48pt) when both fit -> KEPT.
    let shortBothFit = SessionRowMetrics.allocate(rowWidth: 148, titleIdealWidth: 80, directoryIdealWidth: 24)
    checkEqual(shortBothFit.showsDirectory, true, "short fitting dir (app = 24pt) when both fit is kept")
    checkNear(shortBothFit.titleWidth, 80, "short both-fit keeps title width")
    checkNear(shortBothFit.directoryWidth, 24, "short both-fit keeps directory width")

    // Extremely narrow row (W = 20 -> available = 0) with non-empty dir -> hidden, title gets 4.
    let extremeNarrow = SessionRowMetrics.allocate(rowWidth: 20, titleIdealWidth: 50, directoryIdealWidth: 8)
    checkEqual(extremeNarrow.showsDirectory, false, "extremely narrow row hides even short dir when it cannot fit")
    checkNear(extremeNarrow.titleWidth, 4, "extremely narrow row gives title W - 16 = 4")
}

if failures.isEmpty {
    print("session-row-layout: all passed")
} else {
    print("session-row-layout: \(failures.count) failed")
    exit(1)
}
