//
//  HelperSessionKeeping.swift
//  iGhostVT
//

import Foundation

/// Has the helpers of the copy an update replaced take the installed
/// binaries in place, so `MacLaunchAgent` need not register them again,
/// which ends every session.
@MainActor
struct HelperSessionKeeping {
    /// One question to the helper; nil when it did not answer.
    let heldSessionCount: () async -> Int?
    let reloadHelpers: () async -> XPCDaemonTransport.HelperReload?

    private static let reloadRounds = 3
    private static let busyHelperPatience: TimeInterval = 15
    private static let answerPatience: TimeInterval = 10

    func helperKeptItsSessions() async -> Bool {
        guard let held = await heldSessionCountOnceHelperAnswers() else {
            AppLog.warning(.app, "launch agent: the helper did not say whether it holds sessions, any it has end")
            return false
        }
        guard held > 0 else { return false }
        var hasReloaded = false
        for _ in 0 ..< Self.reloadRounds {
            switch await reloadOnceHelperIsFree() {
            case .notNeeded:
                guard let kept = await heldSessionCountOnceHelperAnswers(), kept > 0 else {
                    AppLog.warning(.app, "launch agent: the helper runs the installed binaries with none of its \(held) session(s)")
                    return false
                }
                AppLog.info(
                    .app,
                    "launch agent: the helper \(hasReloaded ? "took" : "already runs") the installed binaries, \(kept) of \(held) session(s) kept",
                )
                return true
            case .underWay:
                hasReloaded = true
                guard await heldSessionCountOnceHelperAnswers() != nil else {
                    AppLog.warning(.app, "launch agent: the helper did not answer after taking the installed binaries")
                    return false
                }
            case .busy, nil:
                AppLog.info(.app, "launch agent: the helper cannot take the installed binaries in place, \(held) session(s) end")
                return false
            }
        }
        AppLog.warning(.app, "launch agent: the helper still does not run the installed binaries, \(held) session(s) end")
        return false
    }

    private func reloadOnceHelperIsFree() async -> XPCDaemonTransport.HelperReload? {
        let deadline = Date().addingTimeInterval(Self.busyHelperPatience)
        while true {
            let reload = await reloadHelpers()
            guard reload == .busy, Date() < deadline else { return reload }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    /// A Mac busy with the app that just opened can miss one question, and
    /// no answer is not an answer of none.
    private func heldSessionCountOnceHelperAnswers() async -> Int? {
        let deadline = Date().addingTimeInterval(Self.answerPatience)
        while Date() < deadline {
            if let count = await heldSessionCount() {
                return count
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return nil
    }
}
