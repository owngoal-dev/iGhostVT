//
//  AlertReading.swift
//  iGhostVT
//

import Foundation

/// An alert that nobody asked for comes up while somebody types, and a key that goes down before it can have been read is
/// no answer to it. One that follows a command is expected, and may be answered at once.
enum AlertReading {
    static let time: TimeInterval = 0.5

    static func isOver(
        for pressedAt: TimeInterval,
        now: TimeInterval,
        shownAt: TimeInterval,
        isUnasked: Bool,
    ) -> Bool {
        // Only asked at first: the time of a key from another program may be anything.
        !isUnasked || pressedAt >= shownAt + time || now > shownAt + time + 1
    }
}
