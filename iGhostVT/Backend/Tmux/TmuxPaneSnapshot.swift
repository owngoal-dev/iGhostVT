import Foundation

struct TmuxPaneSnapshot {
    static let format = "#{pane_width} #{pane_height} #{cursor_x} #{cursor_y} #{alternate_on}"

    let columns: Int
    let rows: Int
    let column: Int
    let row: Int
    let isAlternateScreen: Bool

    init?(_ metadata: String) {
        let fields = metadata.split(whereSeparator: \.isWhitespace)
        let numbers = fields.compactMap { Int($0) }
        guard fields.count == 5, numbers.count == 5, numbers[0] > 0, numbers[1] > 0,
              (0...numbers[0]).contains(numbers[2]), (0..<numbers[1]).contains(numbers[3]),
              (0...1).contains(numbers[4])
        else { return nil }
        columns = numbers[0]
        rows = numbers[1]
        column = min(numbers[2], columns - 1)
        row = numbers[3]
        isAlternateScreen = numbers[4] == 1
    }

    func render(_ output: String) -> Data {
        // capture-pane returns the visible cells without the active screen.
        // Restore that screen before painting so Ghostty applies its scroll
        // behavior to the correct buffer.
        var screen = isAlternateScreen ? "\u{1b}[?1049h" : "\u{1b}[?1049l"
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
