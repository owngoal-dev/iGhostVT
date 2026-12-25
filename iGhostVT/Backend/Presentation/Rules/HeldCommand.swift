//
//  HeldCommand.swift
//  iGhostVT
//

import Foundation

/// UIKit sends a command again and again while its keys are held, and each time it would close one thing more.
struct HeldCommand {
    /// Longer than UIKit waits before it repeats. A click in the menu, with no key at all, comes later than this.
    static let longestWait: TimeInterval = 1

    private var lastSent = -TimeInterval.infinity

    /// Not sent again for a key that is held.
    mutating func keyWentDown() {
        lastSent = -.infinity
    }

    mutating func isRepeat(at now: TimeInterval) -> Bool {
        defer { lastSent = now }
        return now - lastSent < Self.longestWait
    }
}
