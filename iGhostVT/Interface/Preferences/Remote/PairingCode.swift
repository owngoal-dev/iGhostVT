//
//  PairingCode.swift
//  iGhostVT
//

import Foundation

enum PairingCode {
    /// What counts of `text` typed or pasted into the field. Keyboards of other scripts have their own digits.
    static func digits(in text: String) -> String {
        text.compactMap(\.wholeNumberValue)
            .filter { 0 ... 9 ~= $0 }
            .prefix(RemoteAccess.pairingCodeLength)
            .map(String.init)
            .joined()
    }

    /// `123 456`
    static func spaced(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return code.prefix(3) + " " + code.suffix(3)
    }

    /// Minutes and seconds until `date`, never below zero.
    static func timeLeft(until date: Date, from now: Date) -> (minutes: Int, seconds: Int) {
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        return (seconds / 60, seconds % 60)
    }
}
