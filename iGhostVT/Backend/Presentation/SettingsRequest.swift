//
//  SettingsRequest.swift
//  iGhostVT
//

import Combine

/// A page that Settings opens.
enum SettingsRequest {
    case remoteAccess
    case font

    /// Keeps its value, because the request can come before Settings is on screen.
    @MainActor static let pending = CurrentValueSubject<SettingsRequest?, Never>(nil)
}
