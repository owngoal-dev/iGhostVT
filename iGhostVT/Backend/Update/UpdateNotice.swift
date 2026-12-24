//
//  UpdateNotice.swift
//  iGhostVT
//

import Combine

/// Tracks when the running binary was replaced on disk (`ExecutableWatch`) so the user is prompted to relaunch.
@MainActor
final class UpdateNotice: ObservableObject {
    static let shared = UpdateNotice()
    @Published var isPending = false
    /// Set by `MacLaunchAgent` during self-update relaunch to suppress the prompt.
    var isRelaunching = false
}
