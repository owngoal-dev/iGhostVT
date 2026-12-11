//
//  ThemeReportMode.swift
//  iGhostVT
//

import Foundation

/// Streaming scanner for DEC private mode 2031 (color-scheme change reports) across PTY output chunks.
/// Needed so reattached tabs can send `CSI ? 997 ; 1|2 n` once attach output settles.
struct ThemeReportMode {
    private(set) var isEnabled = false

    private enum Phase {
        case ground
        case escape
        case controlSequence
        case privateParameters
    }

    private var phase = Phase.ground
    private var parameter = 0
    private var namesMode = false

    static let mode = 2031

    static func report(isDark: Bool) -> Data {
        Data("\u{1B}[?997;\(isDark ? 1 : 2)n".utf8)
    }

    mutating func reset() {
        self = ThemeReportMode()
    }

    mutating func feed(_ data: Data) {
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var index = 0
            let count = buffer.count
            while index < count {
                if phase == .ground {
                    guard let found = memchr(base + index, 0x1B, count - index) else { return }
                    index = base.distance(to: found.assumingMemoryBound(to: UInt8.self)) + 1
                    phase = .escape
                    continue
                }
                step(base[index])
                index += 1
            }
        }
    }

    private mutating func step(_ byte: UInt8) {
        switch phase {
        case .ground:
            if byte == 0x1B { phase = .escape }
        case .escape:
            switch byte {
            case UInt8(ascii: "["):
                phase = .controlSequence
            case UInt8(ascii: "c"):
                // RIS resets all terminal modes.
                isEnabled = false
                phase = .ground
            case 0x1B:
                break
            default:
                phase = .ground
            }
        case .controlSequence:
            if byte == UInt8(ascii: "?") {
                phase = .privateParameters
                parameter = 0
                namesMode = false
            } else {
                phase = byte == 0x1B ? .escape : .ground
            }
        case .privateParameters:
            switch byte {
            case UInt8(ascii: "0") ... UInt8(ascii: "9"):
                // Cap parameter accumulation so untrusted PTY output cannot overflow.
                if parameter < 100_000 {
                    parameter = parameter * 10 + Int(byte - UInt8(ascii: "0"))
                }
            case UInt8(ascii: ";"):
                namesMode = namesMode || parameter == Self.mode
                parameter = 0
            case UInt8(ascii: "h"), UInt8(ascii: "l"):
                if namesMode || parameter == Self.mode {
                    isEnabled = byte == UInt8(ascii: "h")
                }
                phase = .ground
            case 0x1B:
                phase = .escape
            default:
                phase = .ground
            }
        }
    }
}

final class ThemeReportTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var mode = ThemeReportMode()

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return mode.isEnabled
    }

    func feed(_ data: Data, replacingState: Bool = false) {
        lock.lock()
        if replacingState {
            mode.reset()
        }
        mode.feed(data)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        mode.reset()
        lock.unlock()
    }
}
