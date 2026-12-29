//
//  ThemeReportMode.swift
//  iGhostVT
//

import Foundation

/// Result of scanning a PTY output chunk for DEC private mode 2031 toggles.
struct ThemeReportUpdate: Equatable {
    let isEnabled: Bool
    let didEnable: Bool
    let didDisable: Bool
}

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
    private static let darkReport = Data("\u{1B}[?997;1n".utf8)
    private static let lightReport = Data("\u{1B}[?997;2n".utf8)

    static func report(isDark: Bool) -> Data {
        isDark ? darkReport : lightReport
    }

    /// Recognizes an exact `CSI ? 997 ; 1|2 n` color-scheme report.
    static func parseReport(_ data: Data) -> Bool? {
        if data == darkReport {
            return true
        }
        if data == lightReport {
            return false
        }
        return nil
    }

    mutating func reset() {
        self = ThemeReportMode()
    }

    /// Scans `data` for DEC mode 2031 toggles and returns the resulting enabled state plus
    /// whether mode 2031 transitioned off→on (`didEnable`) or on→off (`didDisable`) in this chunk.
    @discardableResult
    mutating func feed(_ data: Data) -> ThemeReportUpdate {
        let wasEnabledAtStart = isEnabled
        var enabledDuringFeed = false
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
                let wasEnabled = isEnabled
                step(base[index])
                if !wasEnabled, isEnabled {
                    enabledDuringFeed = true
                }
                index += 1
            }
        }
        return ThemeReportUpdate(
            isEnabled: isEnabled,
            didEnable: enabledDuringFeed && isEnabled,
            didDisable: wasEnabledAtStart && !isEnabled,
        )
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

    @discardableResult
    func feed(_ data: Data, replacingState: Bool = false) -> ThemeReportUpdate {
        lock.lock()
        defer { lock.unlock() }
        if replacingState {
            mode.reset()
        }
        return mode.feed(data)
    }

    func reset() {
        lock.lock()
        mode.reset()
        lock.unlock()
    }
}
