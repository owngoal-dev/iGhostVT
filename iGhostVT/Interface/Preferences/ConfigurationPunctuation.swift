//
//  ConfigurationPunctuation.swift
//  iGhostVT
//

import Foundation

enum ConfigurationPunctuation {
    /// The curly quotes and long dashes in `text`, each with what configuration syntax has in its place.
    /// Last first, so that replacing one leaves the ranges before it valid.
    static func corrections(in text: String) -> [(range: NSRange, replacement: String)] {
        guard GhosttyAppConfiguration.straighteningPunctuation(text) != text else { return [] }
        return text.indices.reversed().compactMap { index in
            let character = String(text[index])
            let straight = GhosttyAppConfiguration.straighteningPunctuation(character)
            return straight == character ? nil : (NSRange(index ... index, in: text), straight)
        }
    }
}
