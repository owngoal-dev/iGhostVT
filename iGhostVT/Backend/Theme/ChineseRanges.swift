//
//  ChineseRanges.swift
//  iGhostVT
//

import Foundation

/// Chinese on a Mac, where the first font CoreText comes upon for it can be a Songti or a Myungjo.
enum ChineseRanges {
    /// Each with a character that a font which covers the range has.
    private static let all: [(range: String, sample: Unicode.Scalar)] = [
        ("U+4E00-U+9FFF", "\u{4E00}"),
        ("U+3400-U+4DBF", "\u{3400}"),
        ("U+F900-U+FAFF", "\u{F900}"),
        ("U+3000-U+303F", "\u{3001}"),
        ("U+FF00-U+FFEF", "\u{FF01}"),
    ]

    /// The ranges to name a font for. Ghostty takes that one before the terminal's own font, so those the terminal's
    /// font has must not be among them.
    static func missing(from characters: CharacterSet) -> [String] {
        all.filter { !characters.contains($0.sample) }.map(\.range)
    }
}
