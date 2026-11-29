//
//  ReleaseVersion.swift
//  iGhostVT
//

import Foundation

/// A release as the update checks order them: the marketing version
/// (`CFBundleShortVersionString`, `x.y.z`) and then the build
/// (`CFBundleVersion`).
///
/// A routine release raises only the build — the marketing version moves
/// only once the App Store sells it and takes no more builds for it — so a
/// check that compared marketing versions alone would never find the next
/// release. A release's id is `x.y.z-build` (`1.6.43-456`): the tag is `v`
/// and the id, and every asset is named with it. A tag from before the build
/// joined it (`v1.6.43`) carries no build and counts as build 0, so every
/// release of the same marketing version that has one is newer than it.
/// 1.6.43 (build 455) was the last of those on purpose: the checks of 1.6.42
/// and earlier split a tag on `.` alone, read `43-456` as no number, and
/// would never have offered a tag with a build — a plain `v1.6.43` they
/// offer, and it brings them this.
///
/// Nothing here is the release line two devices compare
/// (`RemoteAccess.wireVersion`): that is the marketing version's major and
/// minor, and the build never enters it.
struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    /// The marketing version's three numbers.
    let components: [Int]
    /// 0 for a release from before the build joined the tag.
    let build: Int

    /// `1.6.43`.
    var marketing: String {
        components.map(String.init).joined(separator: ".")
    }

    /// `1.6.43-456`: the tag without its `v`, and what every asset is named
    /// with. A release without a build is its marketing version alone, as
    /// its tag was.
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

    /// A tag or an id: `v1.6.43-456`, `1.6.43-456`, or one from before the
    /// build joined it, `v1.6.43` (build 0). Anything else — a suffix that
    /// is not a plain number, a fourth component — is nil.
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
