//
//  ShellChoices.swift
//  iGhostVT
//

import Foundation

/// The shells the welcome offers as the default one, and which of them is chosen to begin with.
struct ShellChoices: Equatable {
    /// Never empty.
    let paths: [String]
    let suggested: String
    private let automatic: String?
    private let hasSetting: Bool

    /// `automatic`: what Automatic starts, nil when the helper does not say. `setting`: `Shell.path`, empty for Automatic.
    init?(available: [String], automatic: String?, setting: String) {
        var paths = available
        // One set by hand, or a login shell that is none of the common ones.
        let own = setting.isEmpty ? automatic.flatMap { Self.isBasic($0) ? nil : $0 } : setting
        if let own, !paths.contains(own) {
            paths.insert(own, at: 0)
        }
        let byName = ["zsh", "bash", "fish"].lazy.compactMap { name in
            paths.first { Self.name(of: $0) == name }
        }
        guard let suggested = own ?? byName.first ?? paths.first else { return nil }
        self.paths = paths
        self.suggested = suggested
        self.automatic = automatic
        hasSetting = !setting.isEmpty
    }

    /// What to store for `path`: nothing while Automatic starts that very shell.
    func setting(for path: String) -> String {
        !hasSetting && path == automatic ? "" : path
    }

    var hasOnlyBasicShells: Bool {
        paths.allSatisfy(Self.isBasic)
    }

    /// Prints a prompt written for bash as it is, codes and all.
    static func isBasic(_ path: String) -> Bool {
        ["sh", "dash"].contains(name(of: path))
    }

    static func name(of path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}
