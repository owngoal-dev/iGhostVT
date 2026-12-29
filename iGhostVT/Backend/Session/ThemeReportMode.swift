//
//  ThemeReportMode.swift
//  iGhostVT
//

import Foundation

/// Result of scanning a PTY output chunk for DEC private mode 2031 toggles.
struct ThemeReportUpdate: Equatable {
    let isEnabled: Bool
    /// True whenever a `?2031h` sequence was seen in this chunk and mode 2031 remains enabled at the end
    /// (including re-enabling after an earlier program exited without sending `?2031l`).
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

    /// Resolves whether a terminal palette is dark from its theme hex values, custom `background`/`foreground`
    /// overrides (including empty-value resets), and the host appearance fallback.
    static func resolveIsDark(
        backgroundHex: String?,
        foregroundHex: String?,
        inDarkMode: Bool,
        customEntries: [(key: String, value: String)],
    ) -> Bool {
        var customBackground: Double?
        var customForeground: Double?
        for entry in customEntries {
            if entry.key == "background" {
                customBackground = entry.value.isEmpty ? nil : hexLuminance(entry.value)
            } else if entry.key == "foreground" {
                customForeground = entry.value.isEmpty ? nil : hexLuminance(entry.value)
            }
        }
        if let customBackground, customForeground == nil {
            return customBackground < 0.5
        }
        let background = customBackground ?? backgroundHex.flatMap(hexLuminance)
        let foreground = customForeground ?? foregroundHex.flatMap(hexLuminance)
        guard let background, let foreground else { return inDarkMode }
        return background < foreground
    }

    private static func hexLuminance(_ raw: String) -> Double? {
        var hex = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        func linear(_ channel: Double) -> Double {
            let clamped = min(max(channel, 0), 1)
            return clamped <= 0.039_28 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4)
        }
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    mutating func reset() {
        self = ThemeReportMode()
    }

    /// Scans `data` for DEC mode 2031 toggles and returns the resulting enabled state plus
    /// whether `?2031h` was seen (`didEnable`) or mode 2031 turned off (`didDisable`) in this chunk.
    @discardableResult
    mutating func feed(_ data: Data) -> ThemeReportUpdate {
        let wasEnabledAtStart = isEnabled
        var sawEnable = false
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
                if step(base[index]) {
                    sawEnable = true
                }
                index += 1
            }
        }
        return ThemeReportUpdate(
            isEnabled: isEnabled,
            didEnable: sawEnable && isEnabled,
            didDisable: wasEnabledAtStart && !isEnabled,
        )
    }

    @discardableResult
    private mutating func step(_ byte: UInt8) -> Bool {
        switch phase {
        case .ground:
            if byte == 0x1B { phase = .escape }
            return false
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
            return false
        case .controlSequence:
            if byte == UInt8(ascii: "?") {
                phase = .privateParameters
                parameter = 0
                namesMode = false
            } else {
                phase = byte == 0x1B ? .escape : .ground
            }
            return false
        case .privateParameters:
            switch byte {
            case UInt8(ascii: "0") ... UInt8(ascii: "9"):
                // Cap parameter accumulation so untrusted PTY output cannot overflow.
                if parameter < 100_000 {
                    parameter = parameter * 10 + Int(byte - UInt8(ascii: "0"))
                }
                return false
            case UInt8(ascii: ";"):
                namesMode = namesMode || parameter == Self.mode
                parameter = 0
                return false
            case UInt8(ascii: "h"), UInt8(ascii: "l"):
                phase = .ground
                if namesMode || parameter == Self.mode {
                    let enabling = byte == UInt8(ascii: "h")
                    isEnabled = enabling
                    return enabling
                }
                return false
            case 0x1B:
                phase = .escape
                return false
            default:
                phase = .ground
                return false
            }
        }
    }
}

final class ThemeReportTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var mode = ThemeReportMode()
    private var _allowsForcedSync = false
    private var _isShellInForeground = false

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return mode.isEnabled
    }

    var allowsForcedSync: Bool {
        lock.lock()
        defer { lock.unlock() }
        return mode.isEnabled && _allowsForcedSync
    }

    @discardableResult
    func feed(_ data: Data, replacingState: Bool = false) -> ThemeReportUpdate {
        lock.lock()
        defer { lock.unlock() }
        if replacingState {
            mode.reset()
            _allowsForcedSync = false
        }
        let update = mode.feed(data)
        if update.didEnable {
            _allowsForcedSync = !(replacingState && _isShellInForeground)
        } else if !update.isEnabled {
            _allowsForcedSync = false
        }
        return update
    }

    /// Updates foreground-shell tracking in FIFO order on the transport queue.
    /// When the foreground returns to the shell, stop forcing reports into unrelated programs started
    /// afterwards (in case a prior TUI died without `?2031l`) until a fresh `?2031h` arrives.
    func noteProcess(isShell: Bool) {
        lock.lock()
        if isShell, !_isShellInForeground {
            _allowsForcedSync = false
        }
        _isShellInForeground = isShell
        lock.unlock()
    }

    func reset() {
        lock.lock()
        mode.reset()
        _allowsForcedSync = false
        _isShellInForeground = false
        lock.unlock()
    }
}
