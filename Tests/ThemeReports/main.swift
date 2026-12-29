import Foundation

// The tab's mode 2031 scanner (iGhostVT/Backend/Session/ThemeReportMode.swift)
// against output as a PTY hands it over: cut anywhere, mixed with other
// modes, queries and resets.

var failures: [String] = []

func check(_ chunks: [String], _ expected: Bool, _ description: String) {
    var mode = ThemeReportMode()
    for chunk in chunks {
        mode.feed(Data(chunk.utf8))
    }
    if mode.isEnabled == expected {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description): \(mode.isEnabled) != \(expected)")
        failures.append(description)
    }
}

print("theme reports: mode 2031")
check(["\u{1B}[?2031h"], true, "a set turns it on")
check(["text \u{1B}[?1004;20", "31h more"], true, "a set cut between two reads, among other modes")
check(["\u{1B}", "[", "?", "2031", "h"], true, "a set cut at every byte")
check(["\u{1B}[?2031h\u{1B}[?2031$p"], true, "a query changes nothing")
check(["\u{1B}[?2031h\u{1B}[?1;2031l"], false, "a reset among other modes turns it off")
check(["\u{1B}[?2031h\u{1B}c"], false, "a full reset turns it off")
check(["\u{1B}[?20310h", "\u{1B}[2031h", "\u{1B}[?2032h"], false, "another mode, or a public one, is not it")
check(["\u{1B}[?2031\u{1B}[?2004h"], false, "an escape inside a sequence starts the next one")
check(["\u{1B}[?\(String(repeating: "9", count: 40))h"], false, "a parameter too long to count is not it")
check([String(repeating: "x", count: 100_000) + "\u{1B}[?2031h"], true, "a set after a long run of text")

do {
    var mode = ThemeReportMode()
    mode.feed(Data("\u{1B}[?2031h".utf8))
    mode.reset()
    if mode.isEnabled {
        print("  FAIL a reset forgets the mode")
        failures.append("reset")
    } else {
        print("  ok   a reset forgets the mode")
    }
}

let reports = (ThemeReportMode.report(isDark: true), ThemeReportMode.report(isDark: false))
if reports == (Data("\u{1B}[?997;1n".utf8), Data("\u{1B}[?997;2n".utf8)) {
    print("  ok   the report says 1 for dark, 2 for light")
} else {
    print("  FAIL the report's encoding")
    failures.append("report")
}

do {
    let parsed = (
        ThemeReportMode.parseReport(Data("\u{1B}[?997;1n".utf8)),
        ThemeReportMode.parseReport(Data("\u{1B}[?997;2n".utf8)),
        ThemeReportMode.parseReport(Data("\u{1B}[?997;3n".utf8)),
        ThemeReportMode.parseReport(Data("hello".utf8)),
    )
    if parsed == (true, false, nil, nil) {
        print("  ok   parseReport distinguishes dark, light and unrelated input")
    } else {
        print("  FAIL parseReport returned \(parsed)")
        failures.append("parseReport")
    }
}

do {
    var mode = ThemeReportMode()
    let firstOn = mode.feed(Data("\u{1B}[?2031h".utf8))
    let repeatedOn = mode.feed(Data("\u{1B}[?2031h".utf8))
    let offAndBackOn = mode.feed(Data("\u{1B}[?2031l\u{1B}[?2031h".utf8))
    let turnedOff = mode.feed(Data("\u{1B}[?2031l".utf8))
    let onThenOff = mode.feed(Data("\u{1B}[?2031h\u{1B}[?2031l".utf8))
    let splitPart1 = mode.feed(Data("\u{1B}[?20".utf8))
    let splitPart2 = mode.feed(Data("31h".utf8))
    let ok = firstOn == ThemeReportUpdate(isEnabled: true, didEnable: true, didDisable: false)
        && repeatedOn == ThemeReportUpdate(isEnabled: true, didEnable: true, didDisable: false)
        && offAndBackOn == ThemeReportUpdate(isEnabled: true, didEnable: true, didDisable: false)
        && turnedOff == ThemeReportUpdate(isEnabled: false, didEnable: false, didDisable: true)
        && onThenOff == ThemeReportUpdate(isEnabled: false, didEnable: false, didDisable: false)
        && splitPart1 == ThemeReportUpdate(isEnabled: false, didEnable: false, didDisable: false)
        && splitPart2 == ThemeReportUpdate(isEnabled: true, didEnable: true, didDisable: false)
    if ok {
        print("  ok   feed reports every ?2031h enable and on-to-off disable accurately")
    } else {
        print(
            "  FAIL feed transitions: firstOn=\(firstOn) repeatedOn=\(repeatedOn)"
                + " offAndBackOn=\(offAndBackOn) turnedOff=\(turnedOff) onThenOff=\(onThenOff)"
                + " split=(\(splitPart1), \(splitPart2))"
        )
        failures.append("feed transitions")
    }
}

do {
    let darkThemeInLight = ThemeReportMode.resolveIsDark(
        backgroundHex: "1E1E1E",
        foregroundHex: "FFFFFF",
        inDarkMode: false,
        customEntries: [],
    )
    let lightThemeInDark = ThemeReportMode.resolveIsDark(
        backgroundHex: "FEFFFF",
        foregroundHex: "000000",
        inDarkMode: true,
        customEntries: [],
    )
    let customDarkBg = ThemeReportMode.resolveIsDark(
        backgroundHex: "FEFFFF",
        foregroundHex: "000000",
        inDarkMode: false,
        customEntries: [("background", "#1e1e1e")],
    )
    let customResetBg = ThemeReportMode.resolveIsDark(
        backgroundHex: "FEFFFF",
        foregroundHex: "000000",
        inDarkMode: false,
        customEntries: [("background", "#1e1e1e"), ("background", "")],
    )
    let customPair = ThemeReportMode.resolveIsDark(
        backgroundHex: "1E1E1E",
        foregroundHex: "FFFFFF",
        inDarkMode: true,
        customEntries: [("background", "f5f5f5"), ("foreground", "111111")],
    )
    let fallbackDark = ThemeReportMode.resolveIsDark(
        backgroundHex: nil,
        foregroundHex: nil,
        inDarkMode: true,
        customEntries: [],
    )
    if darkThemeInLight && !lightThemeInDark && customDarkBg && !customResetBg && !customPair && fallbackDark {
        print("  ok   resolveIsDark handles inverted themes, custom overrides, empty resets, and fallback")
    } else {
        print(
            "  FAIL resolveIsDark: darkThemeInLight=\(darkThemeInLight) lightThemeInDark=\(lightThemeInDark)"
                + " customDarkBg=\(customDarkBg) customResetBg=\(customResetBg) customPair=\(customPair)"
                + " fallbackDark=\(fallbackDark)"
        )
        failures.append("resolveIsDark")
    }
}

if failures.isEmpty {
    print("theme reports: all checks passed")
} else {
    print("theme reports: \(failures.count) check(s) failed")
    exit(1)
}
