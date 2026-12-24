//
//  AppEdition.swift
//  iGhostVT
//

/// Compile-time switch between iGhostVT (local daemon + remote) and Ghost Remote (remote-only).
enum AppEdition {
    #if GHOST_REMOTE
        static let isRemoteOnly = true
        static let displayName = "Ghost Remote"
    #else
        static let isRemoteOnly = false
        static let displayName = "iGhostVT"
    #endif
}
