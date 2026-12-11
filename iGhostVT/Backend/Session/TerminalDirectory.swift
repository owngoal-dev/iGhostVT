//
//  TerminalDirectory.swift
//  iGhostVT
//

import Foundation

/// Daemon-reported directory carrying both the real `chdir` path and the user-facing spelling (`~`, `@jb`).
struct TerminalDirectory: Hashable, Codable, Sendable {
    /// Raw kernel path sent back in `startDirectory`; never displayed.
    var path: String
    /// Bootstrap-normalized display spelling supplied by the daemon.
    var display: String

    init(path: String, display: String? = nil) {
        self.path = path
        self.display = display.flatMap { $0.isEmpty ? nil : $0 } ?? path
    }

    /// Already normalized by the daemon; never re-abbreviated client-side (roothide home is under jbroot).
    var label: String {
        display
    }

    var name: String {
        let trimmed = label.hasSuffix("/") && label.count > 1 ? String(label.dropLast()) : label
        guard let slash = trimmed.lastIndex(of: "/"), slash != trimmed.index(before: trimmed.endIndex) else {
            return trimmed
        }
        return String(trimmed[trimmed.index(after: slash)...])
    }

    var isHome: Bool {
        display == "~"
    }

    /// Normalizes a shell OSC 7 fallback (`file://` URL or bare path) before the daemon reports.
    static func abbreviate(_ reported: String?) -> String {
        guard var path = reported, !path.isEmpty else { return "" }
        if path.hasPrefix("file://"), let url = URL(string: path) {
            path = url.path
        }
        return path
    }
}
