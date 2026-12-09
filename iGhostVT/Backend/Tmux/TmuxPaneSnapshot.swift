import Foundation

struct TmuxPaneSnapshot {
    private static let mouseModes = [
        (flag: "mouse_standard_flag", mode: 1000),
        (flag: "mouse_button_flag", mode: 1002),
        (flag: "mouse_all_flag", mode: 1003),
        (flag: "mouse_utf8_flag", mode: 1005),
        (flag: "mouse_sgr_flag", mode: 1006),
    ]
    static let format = (["#{pane_width}", "#{pane_height}", "#{cursor_x}", "#{cursor_y}", "#{alternate_on}"]
        + mouseModes.map { "#{?\($0.flag),1,0}" }).joined(separator: " ")

    let columns: Int
    let rows: Int
    let column: Int
    let row: Int
    let isAlternateScreen: Bool
    private let activeMouseModes: [Int]

    init?(_ metadata: String) {
        let fields = metadata.split(whereSeparator: \.isWhitespace)
        let numbers = fields.compactMap { Int($0) }
        guard fields.count == 5 + Self.mouseModes.count, numbers.count == fields.count,
              numbers[0] > 0, numbers[1] > 0,
              (0...numbers[0]).contains(numbers[2]), (0..<numbers[1]).contains(numbers[3]),
              numbers.dropFirst(4).allSatisfy({ $0 == 0 || $0 == 1 })
        else { return nil }
        columns = numbers[0]
        rows = numbers[1]
        column = min(numbers[2], columns - 1)
        row = numbers[3]
        isAlternateScreen = numbers[4] == 1
        activeMouseModes = zip(Self.mouseModes, numbers.dropFirst(5)).compactMap { mode, enabled in
            enabled == 1 ? mode.mode : nil
        }
    }

    func render(_ output: String) -> Data {
        // capture-pane returns the visible cells without the active screen.
        // Restore that screen before painting so Ghostty applies its scroll
        // behavior to the correct buffer.
        var screen = isAlternateScreen ? "\u{1b}[?1049h" : "\u{1b}[?1049l"
        // Capture may reuse a surface with stale modes from an earlier program.
        for mode in Self.mouseModes {
            screen += "\u{1b}[?\(mode.mode)l"
        }
        for mode in activeMouseModes {
            screen += "\u{1b}[?\(mode)h"
        }
        screen += "\u{1b}[0m\u{1b}[H\u{1b}[2J"
        for (row, line) in output.split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(rows).enumerated() where !line.isEmpty
        {
            screen += "\u{1b}[\(row + 1);1H"
            screen += line
        }
        screen += "\u{1b}[0m\u{1b}[\(row + 1);\(column + 1)H"
        return Data(screen.utf8)
    }
}
