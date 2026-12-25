//
//  AppTermination.swift
//  iGhostVT
//

/// Every way out goes through AppKit, so `applicationWillTerminate` always runs.
@MainActor
enum AppTermination {
    static func terminate() {
        NSApp.terminate(nil)
    }
}
