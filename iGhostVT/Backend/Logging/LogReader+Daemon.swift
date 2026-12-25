//
//  LogReader+Daemon.swift
//  iGhostVT
//

import Foundation

/// The helper's log. Ghost Remote has no helper.
extension LogReader {
    static var daemonURLs: [URL] {
        [iGhostVTProtocol.rotatedDaemonLogPath, iGhostVTProtocol.daemonLogPath].map { URL(fileURLWithPath: $0) }
    }

    /// `DaemonFileLog` format: `MM-dd HH:mm:ss.SSS [pid process] message`.
    static func parseDaemon(_ text: String) -> [LogEntry] {
        parseLines(text) { line, id in
            parseDaemonLine(line, id: id).map(LineOutcome.entry) ?? .continuation(tag: "ighostvtd")
        }
    }

    private static let daemonStampLength = "MM-dd HH:mm:ss.SSS".count

    private static func parseDaemonLine(_ line: Substring, id: Int) -> LogEntry? {
        guard line.count > daemonStampLength + 2 else { return nil }
        let stampEnd = line.index(line.startIndex, offsetBy: daemonStampLength)
        let stamp = line[..<stampEnd]
        guard stamp.allSatisfy({ $0.isNumber || $0 == "-" || $0 == " " || $0 == ":" || $0 == "." }),
              line[stampEnd] == " ", line[line.index(after: stampEnd)] == "[",
              let bracketEnd = line[stampEnd...].firstIndex(of: "]")
        else { return nil }
        let inside = line[line.index(stampEnd, offsetBy: 2) ..< bracketEnd]
        let process = inside.split(separator: " ", maxSplits: 1).last.map(String.init) ?? String(inside)
        let message = line[line.index(after: bracketEnd)...].drop(while: { $0 == " " })
        return LogEntry(
            id: id,
            timestamp: String(stamp),
            level: .info,
            category: process,
            message: String(message),
            text: String(line),
        )
    }
}
