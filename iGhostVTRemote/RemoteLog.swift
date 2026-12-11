import os

/// Logs to unified logging and forwards lines to `ighostvtd` via `sink` (helper runs as mobile and cannot append to root's log file).
enum RemoteLog {
    private static let logger = Logger(subsystem: "wiki.qaq.ighostvtd", category: "remote")
    nonisolated(unsafe) static var sink: ((String) -> Void)?

    static func log(_ message: String) {
        logger.info("\(message, privacy: .public)")
        sink?(message)
    }
}
