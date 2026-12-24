//
//  LaunchRequest.swift
//  iGhostVT
//

import Foundation

@MainActor
enum LaunchRequest {
    private static var isExpected = false
    private static var deferred: [() -> Void] = []
    private static let patience: UInt64 = 1_000_000_000

    /// This launch opens a link or a file. Call before the first window fills its tabs.
    static func expect() {
        isExpected = true
    }

    static func afterwards(_ action: @escaping () -> Void) {
        guard isExpected else {
            action()
            return
        }
        deferred.append(action)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: patience)
            settle()
        }
    }

    static func settle() {
        isExpected = false
        let actions = deferred
        deferred = []
        for action in actions {
            action()
        }
    }
}
