//
//  BodyTrace.swift
//  iGhostVT
//

import Foundation

#if DEBUG
    /// Logs per-second body evaluations of menu-hosting views in debug builds to catch
    /// `TabAttributes` observation regressions that rebuild open UIKit menus during output.
    @MainActor
    enum BodyTrace {
        private static var counts: [String: Int] = [:]
        private static var isFlushScheduled = false

        static func note(_ view: String) {
            counts[view, default: 0] += 1
            guard !isFlushScheduled else { return }
            isFlushScheduled = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let summary = counts.sorted { $0.key < $1.key }
                    .map { "\($0.key)=\($0.value)" }
                    .joined(separator: " ")
                counts = [:]
                isFlushScheduled = false
                AppLog.verbose(.tabs, "menu host bodies in the last second: \(summary)")
            }
        }
    }
#endif
