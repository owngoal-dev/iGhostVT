import Foundation

/// Ghost Remote's wording of the texts in `Shared/Remote/EditionText.swift`, translated in `EditionText.xcstrings`.
enum EditionText {
    private static let table = "EditionText"

    /// Ghost Remote updates other devices only, so a device it has no name for is one too.
    private static func name(_ device: String?) -> String {
        device ?? String(localized: "the other device")
    }

    // MARK: - Versions

    static func olderVersion(on device: String?, ours: String) -> String {
        guard let device else {
            return String(localized: "The other device runs an older version, and this device runs \(ours). Update both to the same version to connect.", table: table)
        }
        return String(localized: "“\(device)” runs an older version, and this device runs \(ours). Update both to the same version to connect.", table: table)
    }

    static func otherVersion(_ theirs: String, on device: String?, ours: String) -> String {
        guard let device else {
            return String(localized: "The other device runs version \(theirs), and this device runs \(ours). Update both to the same version to connect.", table: table)
        }
        return String(localized: "“\(device)” runs version \(theirs), and this device runs \(ours). Update both to the same version to connect.", table: table)
    }

    // MARK: - Relay

    static var notRelayConfiguration: String {
        String(localized: "This file is not a relay configuration.", table: table)
    }

    static var newerRelayConfiguration: String {
        String(localized: "This relay configuration needs a newer version of Ghost Remote.", table: table)
    }

    static var otherRelayVersion: String {
        String(localized: "The relay runs another version. Update the relay or Ghost Remote.", table: table)
    }

    static func otherRelayProtocol(_ theirs: Int, ours: Int) -> String {
        String(localized: "The relay runs protocol \(theirs), this device needs \(ours). Update the relay or Ghost Remote.", table: table)
    }

    // MARK: - Updates

    static var updateNote: String {
        String(localized: "A Mac installs the update on its own and restarts remote access.", table: table)
    }

    static func upToDate(_ version: String, on device: String?) -> String {
        String(localized: "\(name(device)) runs version \(version), the latest.", table: table)
    }

    static func install(_ version: String, on device: String?) -> String {
        guard let device else { return String(localized: "Install version \(version)?", table: table) }
        return String(localized: "Install version \(version) on \(device)?", table: table)
    }

    static func installNote(installed: String, on device: String?, keepsSessions: Bool) -> String {
        keepsSessions
            ? String(localized: "\(name(device)) runs version \(installed). It downloads the notarized update, installs it only if it is signed by the same team, and restarts remote access.", table: table)
            : String(localized: "\(name(device)) runs version \(installed). It downloads the notarized update, installs it only if it is signed by the same team, and restarts remote access. Every terminal on \(name(device)) ends.", table: table)
    }

    static func installNote(onEach devices: String, keepsSessions: Bool) -> String {
        keepsSessions
            ? String(localized: "\(devices) each download the notarized update, install it only if it is signed by the same team, and restart remote access.", table: table)
            : String(localized: "\(devices) each download the notarized update, install it only if it is signed by the same team, and restart remote access. Every terminal on them ends.", table: table)
    }

    static func downloading(_ version: String) -> String {
        String(localized: "Downloading version \(version)", table: table)
    }

    static func version(_ version: String) -> String {
        String(localized: "Version \(version)", table: table)
    }

    static func installing(_ version: String) -> String {
        String(localized: "Installing version \(version)", table: table)
    }

    static func stoppedAnswering(_ device: String, installing version: String, keepsSessions: Bool) -> String {
        keepsSessions
            ? String(localized: "\(device) stopped answering while it installed version \(version). It is most likely restarting remote access.", table: table)
            : String(localized: "\(device) stopped answering while it installed version \(version). It is most likely restarting remote access; open new terminals once it is back.", table: table)
    }

    static func installed(_ version: String) -> String {
        String(localized: "Version \(version) Installed", table: table)
    }

    static func restarting(_ device: String, keepsSessions: Bool) -> String {
        keepsSessions
            ? String(localized: "\(device) is restarting remote access.", table: table)
            : String(localized: "\(device) is restarting remote access. Its terminals ended; open new ones once it is back.", table: table)
    }
}
