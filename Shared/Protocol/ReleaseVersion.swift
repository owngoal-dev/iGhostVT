//
//  ReleaseVersion.swift
//  iGhostVT
//

import Foundation

/// Release ordering for update checks: marketing version (`x.y.z`) then build number.
/// Tags without a build suffix (`v1.6.43`) parse as build 0 so `x.y.z-build` sorts newer.
/// Distinct from `RemoteRelease`, which compares release lines (major.minor) only.
struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    /// The marketing version's three numbers.
    let components: [Int]
    /// 0 for a release from before the build joined the tag.
    let build: Int

    /// `1.6.43`.
    var marketing: String {
        components.map(String.init).joined(separator: ".")
    }

    /// `x.y.z-build` (or `x.y.z` when build is 0).
    var id: String {
        build > 0 ? "\(marketing)-\(build)" : marketing
    }

    var description: String {
        id
    }

    /// `marketing` must be `x.y.z`.
    init?(marketing: String, build: Int = 0) {
        guard build >= 0, let components = Self.marketingComponents(marketing) else { return nil }
        self.components = components
        self.build = build
    }

    /// Parses `[v]x.y.z[-build]`; rejects non-digit suffixes or wrong component counts.
    init?(_ text: String) {
        var text = Substring(text)
        if text.first == "v" {
            text = text.dropFirst()
        }
        let parts = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        var build = 0
        if parts.count == 2 {
            guard let number = Self.number(parts[1]) else { return nil }
            build = number
        }
        self.init(marketing: String(parts[0]), build: build)
    }

    /// What a bundle says it is: `CFBundleShortVersionString` and
    /// `CFBundleVersion`. A build that is missing or not a plain number
    /// counts as 0.
    init?(info: [String: Any]?) {
        guard let marketing = info?["CFBundleShortVersionString"] as? String else { return nil }
        let build = (info?["CFBundleVersion"] as? String).flatMap { Self.number(Substring($0)) } ?? 0
        self.init(marketing: marketing, build: build)
    }

    /// This process's bundle, when it has an Info.plist that says.
    static var installed: ReleaseVersion? {
        ReleaseVersion(info: Bundle.main.infoDictionary)
    }

    static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        if lhs.components != rhs.components {
            return lhs.components.lexicographicallyPrecedes(rhs.components)
        }
        return lhs.build < rhs.build
    }

    /// Whether `candidate` names a newer release than `installed`; false
    /// when either is not a version.
    static func isVersion(_ candidate: String, newerThan installed: String) -> Bool {
        guard let candidate = ReleaseVersion(candidate), let installed = ReleaseVersion(installed) else { return false }
        return candidate > installed
    }

    private static func marketingComponents(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap(number)
        return numbers.count == 3 ? numbers : nil
    }

    /// ASCII digits only: `Int("+1")` would take the sign.
    private static func number(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.count <= 9, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }
}
