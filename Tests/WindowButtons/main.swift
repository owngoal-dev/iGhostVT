import AppKit
import Combine

// The close, minimize and zoom buttons of the Mac window (iGhostVTMac/Window/TerminalWindow.swift): in the middle of
// the tab strip again after everything that makes AppKit lay the title bar out. The window never goes on the screen.

var failures: [String] = []

@MainActor
func check(_ passed: Bool, _ description: String, _ detail: @autoclosure () -> String = "") {
    if passed {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description) \(detail())")
        failures.append(description)
    }
}

@MainActor
func buttons(of window: NSWindow) -> [NSButton] {
    [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(window.standardWindowButton)
}

/// From the top of the window to the middle of each button.
@MainActor
func depths(in window: NSWindow) -> [CGFloat] {
    buttons(of: window).map { window.frame.height - $0.convert($0.bounds, to: nil).midY }
}

/// The turn of the run loop that is under way when the title bar changes ends, in whichever mode that is.
func finishTurn(in mode: RunLoop.Mode = .default) {
    _ = RunLoop.main.run(mode: mode, before: Date())
}

@MainActor
func checkPlaces(in window: NSWindow, after change: String) {
    let depths = depths(in: window)
    let isCentered = depths.count == 3 && depths.allSatisfy { abs($0 - TabStripView.height / 2) <= 0.5 }
    check(isCentered, "in the middle after \(change)", "\(depths), not \(TabStripView.height / 2)")
}

NSApplication.shared.setActivationPolicy(.prohibited)

print("window-buttons: AppKit lays the title bar out")
do {
    let window = TerminalWindow(interface: WindowInterfaceState(), focus: FocusKeeper())
    let columns = buttons(of: window).map(\.frame.minX)
    window.placeButtons()
    checkPlaces(in: window, after: "opening")

    window.title = "one"
    finishTurn()
    checkPlaces(in: window, after: "a new title")

    window.title = "two"
    window.title = "three"
    finishTurn()
    checkPlaces(in: window, after: "two titles in a row")

    window.title = "four"
    finishTurn(in: .eventTracking)
    checkPlaces(in: window, after: "a new title while a menu or a drag is followed")

    check(buttons(of: window).map(\.frame.minX) == columns, "never moved sideways")

    window.setContentSize(NSSize(width: 1000, height: 700))
    finishTurn()
    checkPlaces(in: window, after: "a new size")

    var moves = 0
    let counting = buttons(of: window).map {
        NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: $0).sink { _ in moves += 1 }
    }
    window.title = "five"
    finishTurn()
    let movesOfOneTitle = moves
    for _ in 0 ..< 20 {
        finishTurn()
    }
    check(movesOfOneTitle > 0 && moves == movesOfOneTitle, "then left alone", "\(movesOfOneTitle) moves, then \(moves)")
    withExtendedLifetime(counting) {}
}

print("window-buttons: closed with a move still to come")
do {
    weak var closed: NSWindow?
    autoreleasepool {
        let window = TerminalWindow(interface: WindowInterfaceState(), focus: FocusKeeper())
        closed = window
        window.title = "last"
        window.close()
    }
    for _ in 0 ..< 20 where closed != nil {
        autoreleasepool { finishTurn() }
    }
    check(closed == nil, "the window is gone")
}

if failures.isEmpty {
    print("window-buttons: all checks passed")
} else {
    print("window-buttons: \(failures.count) failed")
    exit(1)
}
