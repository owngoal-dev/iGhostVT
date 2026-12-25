//
//  AppEdition.swift
//  iGhostVT
//

/// Compile-time switch between iGhostVT (local daemon + remote) and Ghost Remote (remote-only).
enum AppEdition {
    #if GHOST_REMOTE
        static let isRemoteOnly = true
        static let displayName = "Ghost Remote"
        static let productName = "GhostRemote"
        static let identifierPrefix = "wiki.qaq.GhostRemote"
        static let bundlePrefix = "wiki.qaq.GhostRemote"
        static let actionPrefix = "ghostremote"
        static let pathMarkLabel = "ghostremote relay-first v1"
    #else
        static let isRemoteOnly = false
        static let displayName = "iGhostVT"
        /// For file names.
        static let productName = "iGhostVT"
        /// For queue labels, notification names and type identifiers.
        static let identifierPrefix = "wiki.qaq.ighostvt"
        /// For menu identifiers and the log.
        static let bundlePrefix = "wiki.qaq.iGhostVT"
        /// For menu items the terminal adds.
        static let actionPrefix = "ighostvt"
        /// What the stored marks of `RemotePathFile` are made from, here and in `ighostvt-cli`. Never change either app's:
        /// the marks on a device would no longer be found.
        static let pathMarkLabel = "ighostvt relay-first v1"
    #endif
}
