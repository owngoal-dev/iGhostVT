import Foundation

/// tmux handles the legacy screen window title (ESC k … ST) itself, but
/// also forwards it in %output. Ghostty would print the title as pane text.
struct TmuxPaneOutput {
    private enum State {
        case ground, escape, screenTitle, screenTitleEscape
        case controlString(endsWithBell: Bool)
        case controlStringEscape(endsWithBell: Bool)
    }

    private var state = State.ground

    mutating func consume(_ data: Data) -> Data {
        let escape: UInt8 = 0x1b
        if case .ground = state, !data.contains(escape) { return data }

        var output = Data()
        output.reserveCapacity(data.count)
        for byte in data {
            switch state {
            case .ground:
                if byte == escape {
                    state = .escape
                } else {
                    output.append(byte)
                }
            case .escape:
                emitEscape(byte, into: &output)
            case .screenTitle:
                switch byte {
                case escape: state = .screenTitleEscape
                case 0x07, 0x18, 0x1a: state = .ground // BEL, CAN, SUB
                default: break
                }
            case .screenTitleEscape:
                if byte == 0x5c { // ST
                    state = .ground
                } else {
                    // An ESC also aborts an unterminated title and begins
                    // a new escape sequence.
                    emitEscape(byte, into: &output)
                }
            case let .controlString(endsWithBell):
                output.append(byte)
                switch byte {
                case escape: state = .controlStringEscape(endsWithBell: endsWithBell)
                case 0x07 where endsWithBell: state = .ground
                case 0x18, 0x1a: state = .ground
                default: break
                }
            case let .controlStringEscape(endsWithBell):
                output.append(byte)
                // DCS passthrough can carry escaped ESC bytes. Leave the
                // contents of such strings to the terminal's parser.
                switch byte {
                case 0x5c, 0x18, 0x1a: state = .ground
                case 0x07 where endsWithBell: state = .ground
                default: state = .controlString(endsWithBell: endsWithBell)
                }
            }
        }
        return output
    }

    private mutating func emitEscape(_ byte: UInt8, into output: inout Data) {
        switch byte {
        case 0x6b: // k
            state = .screenTitle
        case 0x1b:
            output.append(0x1b)
            state = .escape
        case 0x50, 0x58, 0x5d, 0x5e, 0x5f: // DCS, SOS, OSC, PM, APC
            output.append(contentsOf: [0x1b, byte])
            state = .controlString(endsWithBell: byte == 0x5d)
        default:
            output.append(contentsOf: [0x1b, byte])
            state = .ground
        }
    }
}
