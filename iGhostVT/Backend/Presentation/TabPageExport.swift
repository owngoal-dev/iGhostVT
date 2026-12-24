//
//  TabPageExport.swift
//  iGhostVT
//

import Foundation

@MainActor
enum TabPageExport {
    static func pageText(of tab: TerminalTab) -> String {
        var rows = tab.snapshotPreview()
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { row in
                var row = row
                while let last = row.last, last == " " || last == "\t" {
                    row = row.dropLast()
                }
                return String(row)
            }
        // Drop only trailing blank rows so the first row's leading indentation stays intact.
        while rows.last?.isEmpty == true {
            rows.removeLast()
        }
        return rows.joined(separator: "\n")
    }

    static func exportText(of tab: TerminalTab, in window: PlatformWindow?) {
        let text = pageText(of: tab)
        let base = tab.displayTitle
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            // A file name holds 255 bytes; a title can be longer, and the write would fail.
            .prefix(60)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(base.isEmpty ? "Terminal" : base).txt")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return
        }
        ShareSheet.present(url, in: window)
    }
}
