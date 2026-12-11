import Foundation

/// Infers a fallback tab title from plain typed commands when the shell emits no OSC 2 title.
/// `TerminalSessionStore` verifies the line is visible on screen before accepting it (blocking passwords).
final class CommandTitleTracker: @unchecked Sendable {
    var onCommand: (@Sendable (String) -> Void)?

    private let lock = NSLock()
    private var buffer: [UInt8] = []
    private var abandoned = false
    private static let maximumLength = 256

    func consume(_ data: Data) {
        // Emit only the last completed line per chunk so large pastes trigger at most one viewport read.
        var completed: String?
        lock.lock()
        for byte in data {
            switch byte {
            case 0x0D, 0x0A: // Return / Enter
                if !abandoned, !buffer.isEmpty,
                   let line = String(bytes: buffer, encoding: .utf8)?.trimmingCharacters(in: .whitespaces),
                   Self.isPlausibleCommand(line)
                {
                    completed = line
                }
                buffer.removeAll(keepingCapacity: true)
                abandoned = false

            case 0x7F, 0x08: // Delete / Backspace
                if buffer.isEmpty {
                    break
                }
                // Drop a complete UTF-8 scalar; `popLast` avoids crashing if only continuation bytes remained.
                while let last = buffer.last, last & 0xC0 == 0x80 {
                    buffer.removeLast()
                }
                _ = buffer.popLast()

            case 0x00 ... 0x1F: // ESC, Tab, line-editing controls
                buffer.removeAll(keepingCapacity: true)
                abandoned = true

            default:
                if abandoned {
                    break
                }
                buffer.append(byte)
                if buffer.count > Self.maximumLength {
                    buffer.removeAll(keepingCapacity: true)
                    abandoned = true
                }
            }
        }
        lock.unlock()

        if let completed, let onCommand {
            onCommand(completed)
        }
    }

    func reset() {
        lock.lock()
        buffer.removeAll(keepingCapacity: true)
        abandoned = false
        lock.unlock()
    }

    static func isPlausibleCommand(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        guard first.isLetter || first.isNumber
            || first == "/" || first == "." || first == "~" || first == "_"
        else { return false }
        return !line.contains { $0.isNewline }
    }
}
