//
//  TerminalTextLink.swift
//  iGhostVT
//

import Foundation

enum TerminalTextLink {
    /// The one web address `text` is, its rows joined; nil when there is anything else in it.
    static func url(in text: String) -> URL? {
        guard text.utf16.count <= 4096 else { return nil }
        let rows = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let candidate = rows.joined()
        guard !candidate.isEmpty,
              !candidate.contains(where: \.isWhitespace),
              !rows.dropFirst().contains(where: { $0.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil }),
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
              let match = detector.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)),
              match.range.length == (candidate as NSString).length,
              let url = match.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }
}
