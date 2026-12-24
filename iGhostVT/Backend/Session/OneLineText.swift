import Foundation

/// Joins a multi-row terminal selection into one line, closing mid-word wraps at the right edge
/// (or across CJK characters), collapsing shell continuations, and inserting spaces at word breaks.
enum OneLineText {
    /// Column tolerance short of the terminal width still treated as reaching the wrap edge.
    static let edgeSlack = 4

    /// Whether anything in `text` shows. A title made of control or zero-width characters would name a tab with nothing.
    static func hasVisibleText(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let properties = scalar.properties
            return !properties.isWhitespace && !properties.isDefaultIgnorableCodePoint
                && properties.generalCategory != .control && properties.generalCategory != .format
        }
    }

    static func join(_ text: String, columns: Int?) -> String? {
        let rows = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard rows.count > 1 else { return nil }
        let width = columns ?? rows.map { displayWidth(of: $0) }.max() ?? 0
        var line = ""
        var previous: (raw: Substring, index: Int)?
        for (index, raw) in rows.enumerated() {
            let content = raw.drop { $0 == " " || $0 == "\t" }
            guard !content.isEmpty else { continue }
            if let previous {
                line = trimmingTrailingBlanks(line)
                let gap = index > previous.index + 1
                    ? " "
                    : separator(
                        after: previous.raw,
                        isFirst: previous.index == 0,
                        before: raw,
                        width: width,
                        line: &line
                    )
                line += gap
            }
            line += content
            previous = (raw, index)
        }
        line = trimmingTrailingBlanks(line)
        return line.isEmpty ? nil : line
    }

    private static func separator(
        after raw: Substring,
        isFirst: Bool,
        before next: Substring,
        width: Int,
        line: inout String,
    ) -> String {
        let text = trimmingTrailingBlanks(raw)
        if text.hasSuffix("\\"), text.dropLast().last.map({ $0 == " " || $0 == "\t" }) ?? true {
            line = trimmingTrailingBlanks(line.dropLast())
            return line.isEmpty ? "" : " "
        }
        if text.count != raw.count { return " " }
        let nextContent = next.drop { $0 == " " || $0 == "\t" }
        guard let last = text.last, let first = nextContent.first else { return " " }
        if isWide(last), isWide(first) { return "" }
        let tail = text.reversed().prefix { $0 != " " && $0 != "\t" }
        let head = nextContent.prefix { $0 != " " && $0 != "\t" }
        if isFirst {
            // Selection start column is unknown; a single-word first row is treated as a split-word tail.
            if tail.count == text.count { return "" }
        } else {
            let end = displayWidth(of: raw) % max(width, 1)
            if end != 0, end < width - edgeSlack { return " " }
        }
        let indent = displayWidth(of: next.prefix { $0 == " " || $0 == "\t" })
        let word = displayWidth(of: tail) + displayWidth(of: head)
        return word > width - indent ? "" : " "
    }

    private static func trimmingTrailingBlanks(_ text: some StringProtocol) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let before = text.index(before: end)
            guard text[before] == " " || text[before] == "\t" else { break }
            end = before
        }
        return String(text[..<end])
    }

    static func displayWidth(of text: some Sequence<Character>) -> Int {
        text.reduce(0) { $0 + (isWide($1) ? 2 : 1) }
    }

    static func isWide(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        if character.unicodeScalars.count > 1, scalar.properties.isEmojiPresentation || character.unicodeScalars.contains("\u{FE0F}") {
            return true
        }
        switch scalar.value {
        case 0x1100 ... 0x115F, 0x2E80 ... 0x303E, 0x3041 ... 0x33FF, 0x3400 ... 0x4DBF,
             0x4E00 ... 0x9FFF, 0xA000 ... 0xA4CF, 0xAC00 ... 0xD7A3, 0xF900 ... 0xFAFF,
             0xFE30 ... 0xFE4F, 0xFF00 ... 0xFF60, 0xFFE0 ... 0xFFE6,
             0x1F300 ... 0x1F64F, 0x1F900 ... 0x1F9FF, 0x20000 ... 0x3FFFD:
            return true
        default:
            return scalar.properties.isEmojiPresentation
        }
    }
}
