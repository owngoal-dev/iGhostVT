//
//  LicenseCatalog.swift
//  iGhostVT
//

import Foundation

/// One bundled license row from `Licenses.json` (`Scripts/collect-licenses.py`).
struct LicenseEntry: Decodable, Identifiable {
    let name: String
    let version: String?
    /// A short identifier ("MIT", "Apache-2.0") the collector read off the
    /// text; "Other" when it recognised none.
    let license: String
    let url: String
    let text: String

    var id: String {
        "\(name)@\(version ?? "")"
    }

    var homepage: URL? {
        url.isEmpty ? nil : URL(string: url)
    }

    var licenseName: String {
        switch license {
        case "MIT": String(localized: "MIT License")
        case "Apache-2.0": String(localized: "Apache 2.0")
        default: license
        }
    }

    /// "MIT · 1.5.1" — the identifier, then the version when there is one.
    var summary: String {
        [license, version].compactMap(\.self).joined(separator: " · ")
    }

    /// Shortens 40-char commit hashes to 7 chars for list rows; detail view keeps full commit.
    var shortSummary: String {
        guard let version,
              version.count == 40,
              version.allSatisfy(\.isHexDigit)
        else { return summary }
        return [license, String(version.prefix(7))].joined(separator: " · ")
    }
}

enum LicenseCatalog {
    /// Bundled licenses in collector order; empty if the Collect Licenses phase did not run.
    static let entries: [LicenseEntry] = {
        guard let url = Bundle.main.url(forResource: "Licenses", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([LicenseEntry].self, from: data)
        else { return [] }
        return entries
    }()

    /// What the app's own license, the first one, disclaims: word for word, without the line breaks of the file.
    static var disclaimer: String? {
        guard let text = entries.first?.text, let start = text.range(of: "THE SOFTWARE IS PROVIDED")?.lowerBound else { return nil }
        return text[start...].split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}
