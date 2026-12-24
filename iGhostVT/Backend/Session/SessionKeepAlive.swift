//
//  SessionKeepAlive.swift
//  iGhostVT
//

import Foundation

/// Controls whether local daemon sessions survive app termination; forced on while remote access is enabled.
enum SessionKeepAlive {
    static let key = "Session.keepAlive"
    /// Cached from `HostSessionWatcher` so quit can decide synchronously without querying the daemon.
    static let remoteAccessKey = "Session.remoteAccessOn"

    static var isEnabled: Bool {
        isHeldByRemoteAccess || (UserDefaults.standard.object(forKey: key) as? Bool ?? true)
    }

    static var isHeldByRemoteAccess: Bool {
        UserDefaults.standard.bool(forKey: remoteAccessKey)
    }

    static func noteRemoteAccess(_ isOn: Bool) {
        guard isOn != isHeldByRemoteAccess else { return }
        UserDefaults.standard.set(isOn, forKey: remoteAccessKey)
    }
}
