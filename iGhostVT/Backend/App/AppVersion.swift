//
//  AppVersion.swift
//  iGhostVT
//

import Foundation

enum AppVersion {
    /// "1.1.0 (87)"
    static var description: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
