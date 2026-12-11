import os

/// Public interpolations are intentional for on-device debugging (only ids, pids, and executable paths).
enum DaemonLog {
    static let server = Logger(subsystem: "wiki.qaq.ighostvtd", category: "server")
    static let sessions = Logger(subsystem: "wiki.qaq.ighostvtd", category: "sessions")
}
