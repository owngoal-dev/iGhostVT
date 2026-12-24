//
//  SettingsRequest.swift
//  iGhostVT
//

import Combine

enum SettingsRequest {
    /// Settings opens Remote Access; keeps its value, because the request can come before Settings is on screen.
    @MainActor static let remoteAccess = CurrentValueSubject<Bool, Never>(false)
}
