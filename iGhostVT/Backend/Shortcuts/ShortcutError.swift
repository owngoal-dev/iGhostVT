//
//  ShortcutError.swift
//  iGhostVT
//

/// Errors surfaced to Shortcuts when a terminal intent fails.
enum ShortcutError: Error {
    case daemonUnreachable
    case timedOut
    case unknownSession
    case sessionBusy
    case sessionLimitReached
    /// The session's program is not reading its terminal and the daemon is
    /// already holding all the input it will hold for it.
    case inputBacklog
    case spawnFailed
    case refused(String)
    case sessionLingered
    case commandTimedOut
    case noWindow
}
