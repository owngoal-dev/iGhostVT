//
//  SessionLaunch.swift
//  iGhostVT
//

import Foundation

/// Controls whether a cold-launched window opens a fresh local shell when there is nothing to resume.
enum SessionLaunch {
    static let key = "Session.openAtLaunch"

    static var opensNewSession: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
