import Foundation

enum Observed: Equatable {
    case begin, attached, end
    case exited(String)
    case diagnostic(String)
    case reply(command: Bool, failed: Bool, String)
    case pane(UInt64, Data)
    case windowsChanged(UInt64?)
    case paused(UInt64)
}

func check(_ condition: Bool, _ message: String) {
    guard condition else {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}

func observe(_ chunks: [Data], _ label: String) -> (Data, [Observed]) {
    var framing = TmuxControlFraming()
    var parser: TmuxControlParser?
    var shell = Data()
    var events: [Observed] = []
    for chunk in chunks {
        framing.consume(chunk) { piece in
            switch piece {
            case let .shell(text):
                shell.append(text)
            case .begin:
                parser = TmuxControlParser()
                events.append(.begin)
            case .end:
                parser = nil
                events.append(.end)
            case let .control(bytes):
                let parsed = parser?.consume(bytes) { event in
                    switch event {
                    case .attached: events.append(.attached)
                    case let .exited(reason): events.append(.exited(reason))
                    case let .diagnostic(text): events.append(.diagnostic(text))
                    case let .output(pane, bytes): events.append(.pane(pane, bytes))
                    case let .reply(command, failed, body): events.append(.reply(command: command, failed: failed, body))
                    case let .windowsChanged(window): events.append(.windowsChanged(window))
                    case let .paused(pane): events.append(.paused(pane))
                    }
                }
                check(parsed == true, "\(label): rejected control bytes")
            }
        }
    }
    check(!framing.isInControlMode, "\(label): control frame did not end")
    return (shell, events)
}

func fixture(_ name: String, wire: String, shell: String, events: [Observed]) {
    let bytes = Data(wire.utf8)
    func verify(_ chunks: [Data], _ label: String) {
        let (actualShell, actualEvents) = observe(chunks, label)
        check(actualShell == Data(shell.utf8), "\(label): shell bytes changed: \(actualShell.debugDescription)")
        check(actualEvents == events, "\(label): unexpected events: \(actualEvents)")
    }
    verify([bytes], "\(name) in one chunk")
    verify(bytes.map { Data([$0]) }, "\(name) one byte at a time")
    for offset in bytes.indices {
        verify([bytes[..<offset], bytes[offset...]], "\(name) split at byte \(offset)")
    }
}

let dcs = "\u{1b}P1000p"
let st = "\u{1b}\\"

check(TmuxPaneSnapshot("80 24 4 2 2 0 0 0 0 0") == nil, "reject an invalid screen mode")
let pendingWrap = TmuxPaneSnapshot("80 24 80 2 1 0 0 0 0 0")
check(pendingWrap?.column == 79, "keep the cursor on the last column after a full row")
let fullGrid = TmuxPaneGrid(columns: 71, rows: 17)
let keyboardGrid = TmuxPaneGrid(columns: 71, rows: 9)
check(!fullGrid.canReplay(view: fullGrid, engine: nil), "wait for the initial Ghostty backend resize")
check(!keyboardGrid.canReplay(view: keyboardGrid, engine: fullGrid), "the UIKit resize can arrive before Ghostty reflows")
check(!keyboardGrid.canReplay(view: fullGrid, engine: keyboardGrid), "the Ghostty resize can arrive before SwiftUI publishes it")
check(keyboardGrid.canReplay(view: keyboardGrid, engine: keyboardGrid), "replay as soon as both sizes match")

fixture(
    "attach, resize, output and command failure",
    wire: "shell before" + dcs
        + "%begin 1796740575 288 0\r\n%end 1796740575 288 0\r\n%session-changed $0 probe\r\n"
        + "%begin 1796740575 293 1\r\n%end 1796740575 293 1\r\n"
        + "%layout-change @0 b89d,79x15,0,0,0 b89d,79x15,0,0,0 *\r\n"
        + "%output %42 \\033[0m中文\\015\\012\r\n"
        + "%extended-output %42 15 : slash\\134\\377\r\n"
        + "%unknown-event future\r\n%pause %42\r\n"
        + "%begin 1796740575 298 1\r\nmissing pane\r\n%error 1796740575 298 1\r\n"
        + "%exit\r\n" + st + "shell after",
    shell: "shell beforeshell after",
    events: [
        .begin, .reply(command: false, failed: false, ""), .attached,
        .reply(command: true, failed: false, ""), .windowsChanged(0),
        .pane(42, Data("\u{1b}[0m中文\r\n".utf8)),
        .pane(42, Data(Array("slash\\".utf8) + [255])), .paused(42),
        .reply(command: true, failed: true, "missing pane\n"), .exited(""), .end,
    ],
)

fixture(
    "terminal escapes inside a guarded reply",
    wire: dcs + "%session-changed $0 probe\n"
        + "%begin 1 8 1\n%exit\n" + st + "still reply\n"
        + "%end 1 9 1\n%end 1 8 1\n"
        + "%exit detached\r\n" + st + "ordinary shell",
    shell: "ordinary shell",
    events: [
        .begin, .attached,
        .reply(command: true, failed: false, "%exit\n" + st + "still reply\n%end 1 9 1\n"),
        .exited("detached"), .end,
    ],
)

fixture(
    "unrelated DCS and two sessions",
    wire: "\u{1b}P1001pother" + st + dcs + "%session-changed $1 one\n%exit\n" + st
        + dcs + "%session-changed $2 two\n%exit\n" + st,
    shell: "\u{1b}P1001pother" + st,
    events: [.begin, .attached, .exited(""), .end, .begin, .attached, .exited(""), .end],
)

// zsh sets both the OSC title and the screen window name before running a
// command. Only the latter should disappear from the forwarded pane stream.
let passthrough = "\u{1b}Ptmux;\u{1b}\u{1b}knested\u{1b}\u{1b}\\" + st
let paneWithTitles = Data(("echo\r\n\u{1b}]2;whoami" + st + passthrough + "\u{1b}kwhoami" + st
    + "\u{1b}[32m中文\u{1b}[0m\r\n\u{1b}kbad title\u{1b}[Hdone").utf8)
let paneWithoutScreenTitles = Data(("echo\r\n\u{1b}]2;whoami" + st + passthrough
    + "\u{1b}[32m中文\u{1b}[0m\r\n\u{1b}[Hdone").utf8)
for split in 0...paneWithTitles.count {
    var filter = TmuxPaneOutput()
    let output = filter.consume(paneWithTitles.prefix(split)) + filter.consume(paneWithTitles.dropFirst(split))
    check(output == paneWithoutScreenTitles, "screen title filter with byte split at \(split)")
}
var titleFilter = TmuxPaneOutput()
let bytewiseOutput = paneWithTitles.reduce(into: Data()) { $0.append(titleFilter.consume(Data([$1]))) }
check(bytewiseOutput == paneWithoutScreenTitles, "screen title filter with one byte per chunk")

if CommandLine.arguments.count == 2 {
    let wire = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let (shell, events) = observe(wire.map { Data([$0]) }, "real tmux")
    check(shell.isEmpty, "real tmux: control bytes leaked into the shell")
    check(events.first == .begin && events.contains(.attached) && events.suffix(2) == [.exited(""), .end],
          "real tmux: attach or detach was lost")
    var output = Data()
    var filter = TmuxPaneOutput()
    var lastReply: String?
    var pendingSnapshot: TmuxPaneSnapshot?
    var screens: [Bool: String] = [:]
    var primaryGrids: [TmuxPaneGrid] = []
    for event in events {
        switch event {
        case let .pane(0, data): output.append(filter.consume(data))
        case let .reply(command, failed, body) where command:
            check(!failed, "real tmux: command failed: \(body)")
            lastReply = body
            if let snapshot = pendingSnapshot {
                screens[snapshot.isAlternateScreen] = String(decoding: snapshot.render(body), as: UTF8.self)
                if !snapshot.isAlternateScreen {
                    let grid = TmuxPaneGrid(columns: snapshot.columns, rows: snapshot.rows)
                    check(body.contains("TMUX-LIVE"), "real tmux: recover existing text without new pane output")
                    primaryGrids.append(grid)
                }
                pendingSnapshot = nil
            } else {
                pendingSnapshot = TmuxPaneSnapshot(body)
            }
        default: break
        }
    }
    check(String(decoding: output, as: UTF8.self).contains("TMUX-LIVE"), "real tmux: pane did not echo input")
    let visible = String(decoding: output, as: UTF8.self)
    check(visible.contains("VISIBLE-PANE-LINE") && !visible.contains("HIDDEN-WINDOW-TITLE"),
          "real tmux: screen title was forwarded or visible output was lost")
    check(events.contains { event in
        guard case let .reply(true, false, body) = event else { return false }
        return body.hasPrefix("71 17 ")
    }, "real tmux: pane size reply did not match resize")
    check(lastReply?.contains("TMUX-LIVE") == true, "real tmux: capture did not contain the pane output")
    check(primaryGrids == [fullGrid, keyboardGrid, fullGrid],
          "real tmux: capture the idle pane at each size after showing and hiding the keyboard")
    check(screens[true]?.hasPrefix("\u{1b}[?1049h") == true && screens[true]?.contains("TMUX-ALTERNATE") == true,
          "real tmux: restore the alternate screen before painting it")
    check(screens[false]?.hasPrefix("\u{1b}[?1049l") == true && screens[false]?.contains("TMUX-LIVE") == true,
          "real tmux: return to the primary screen before painting it")
    check(screens[true]?.contains("\u{1b}[?1003h\u{1b}[?1006h") == true,
          "real tmux: restore all-motion tracking and SGR mouse reports")
    check(screens[false]?.contains("\u{1b}[?1003l") == true
        && screens[false]?.contains("\u{1b}[?1006l") == true
        && screens[false]?.contains("\u{1b}[?1003h") == false
        && screens[false]?.contains("\u{1b}[?1006h") == false,
        "real tmux: clear previous mouse reporting when it is no longer active")
    print("real tmux: attach, resize, window and pane operations, typed input, pane output, capture, detach passed")
}

if CommandLine.arguments.count == 3 {
    let wire = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let expected = CommandLine.arguments[2]
    let (_, events) = observe(wire.map { Data([$0]) }, "failed tmux attach")
    check(events.first == .begin && !events.contains(.attached) && events.last == .end,
          "failed tmux attach: expected an unattached control frame")
    check(events.contains { event in
        switch event {
        case let .reply(false, true, body), let .diagnostic(body), let .exited(body):
            return body.contains(expected)
        default: return false
        }
    }, "failed tmux attach: missing server diagnostic \(expected)")
    print("real tmux: received startup failure: \(expected)")
}

print("tmux framing and Rust bridge tests passed")
