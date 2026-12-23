//
//  FindTerm.swift
//  iGhostVT
//

import Foundation

/// What a find looks for, made from typed or selected text.
enum FindTerm {
    private static let maximumLength = 512

    /// The first line, without control characters. Its spaces are the user's own and stay.
    static func typed(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let printable = line.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String(printable).prefix(maximumLength))
    }

    /// The same without the spaces around it, nil when nothing is left. A line selected whole brings
    /// its indent, which other lines may not share, and its trailing spaces, which Ghostty's search
    /// does not see: with those the term would miss the very line it came from.
    static func selected(_ text: String) -> String? {
        let term = typed(text).trimmingCharacters(in: .whitespaces)
        return term.isEmpty ? nil : term
    }
}
