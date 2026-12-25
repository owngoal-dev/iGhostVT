//
//  AlertReading.swift
//  iGhostVT
//

import Foundation

/// An alert that nobody asked for comes up while somebody types, and a key that goes down before it can have been read is
/// no answer to it. One that follows a command is expected, and may be answered at once.
enum AlertReading {
    static let time: TimeInterval = 0.5

    /// When a key went down, however late the app comes to it. A program that makes keys, as one that remaps them does, may
    /// leave their time at 0 or get it wrong. Whoever types through it is still to be able to answer: then it is `now`.
    static func pressTime(_ stamp: TimeInterval, now: TimeInterval, shownAt: TimeInterval) -> TimeInterval {
        // No key has been waiting since a minute before the alert.
        stamp > max(0, shownAt - 60) && stamp <= now ? stamp : now
    }

    static func isOver(
        for stamp: TimeInterval,
        now: TimeInterval,
        shownAt: TimeInterval,
        isUnasked: Bool,
    ) -> Bool {
        !isUnasked || pressTime(stamp, now: now, shownAt: shownAt) >= shownAt + time
    }
}
