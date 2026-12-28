import Foundation

/// The texts that name iGhostVT, in the places Ghost Remote shows too. Ghost Remote words them itself, in
/// `GhostRemote/EditionText.swift`: a text added here is needed there. One that fits both apps does not belong here.
enum EditionText {
    // MARK: - Versions

    /// `device` nil: "the other device".
    static func olderVersion(on device: String?, ours: String) -> String {
        guard let device else {
            return String.localizedStringWithFormat(
                NSLocalizedString(
                    "The other device runs an older version of iGhostVT, and this device runs %@. Update both to the same version to connect.",
                    comment: "%@ is this device's version",
                ),
                ours,
            )
        }
        return String.localizedStringWithFormat(
            NSLocalizedString(
                "“%1$@” runs an older version of iGhostVT, and this device runs %2$@. Update both to the same version to connect.",
                comment: "%1$@ is the other device, %2$@ this device's version",
            ),
            device,
            ours,
        )
    }

    /// `device` nil: "the other device".
    static func otherVersion(_ theirs: String, on device: String?, ours: String) -> String {
        guard let device else {
            return String.localizedStringWithFormat(
                NSLocalizedString(
                    "The other device runs iGhostVT %1$@, and this device runs %2$@. Update both to the same version to connect.",
                    comment: "%1$@ is the other device's version, %2$@ this device's",
                ),
                theirs,
                ours,
            )
        }
        return String.localizedStringWithFormat(
            NSLocalizedString(
                "“%1$@” runs iGhostVT %2$@, and this device runs %3$@. Update both to the same version to connect.",
                comment: "%1$@ is the other device, %2$@ its version, %3$@ this device's version",
            ),
            device,
            theirs,
            ours,
        )
    }

    // MARK: - Relay

    static var notRelayConfiguration: String {
        String(localized: "This file is not an iGhostVT relay configuration.")
    }

    static var newerRelayConfiguration: String {
        String(localized: "This relay configuration needs a newer version of iGhostVT.")
    }

    static var otherRelayVersion: String {
        String(localized: "The relay runs another version. Update the relay or iGhostVT.")
    }

    static func otherRelayProtocol(_ theirs: Int, ours: Int) -> String {
        String.localizedStringWithFormat(
            NSLocalizedString(
                "The relay runs protocol %1$lld, this device needs %2$lld. Update the relay or iGhostVT.",
                comment: "Relay status; two protocol version numbers",
            ),
            theirs,
            ours,
        )
    }

    // MARK: - Fonts

    static var newerFont: String {
        String(localized: "This font needs a newer version of iGhostVT.")
    }

    // MARK: - Updates

    static var updateNote: String {
        String(
            localized: "A Mac installs the latest iGhostVT on its own and restarts it. A jailbroken device updates through its package manager."
        )
    }

    /// `device` nil: this Mac.
    static func upToDate(_ version: String, on device: String?) -> String {
        guard let device else { return String(localized: "iGhostVT \(version) is the latest version.") }
        return String(localized: "\(device) runs iGhostVT \(version), the latest version.")
    }

    /// `device` nil: this Mac, or several devices the message names.
    static func install(_ version: String, on device: String?) -> String {
        guard let device else { return String(localized: "Install iGhostVT \(version)?") }
        return String(localized: "Install iGhostVT \(version) on \(device)?")
    }

    /// `device` nil: this Mac.
    static func installNote(installed: String, on device: String?, keepsSessions: Bool) -> String {
        switch (device, keepsSessions) {
        case let (device?, true):
            String(localized: "\(device) runs iGhostVT \(installed). It downloads the notarized update, installs it only if it is signed by the same team, and relaunches iGhostVT.")
        case let (device?, false):
            String(localized: "\(device) runs iGhostVT \(installed). It downloads the notarized update, installs it only if it is signed by the same team, and relaunches iGhostVT. Every terminal on \(device) ends.")
        case (nil, true):
            String(localized: "iGhostVT downloads the notarized update, installs it only if it is signed by the same team, and relaunches.")
        case (nil, false):
            String(localized: "iGhostVT downloads the notarized update, installs it only if it is signed by the same team, and relaunches. Every terminal on this Mac ends.")
        }
    }

    static func installNote(onEach devices: String, keepsSessions: Bool) -> String {
        keepsSessions
            ? String(
                localized: "\(devices) each download the notarized update, install it only if it is signed by the same team, and relaunch iGhostVT.",
                comment: "Confirming an update of several paired Macs whose terminals all keep running; the list names them",
            )
            : String(
                localized: "\(devices) each download the notarized update, install it only if it is signed by the same team, and relaunch iGhostVT. Every terminal on them ends.",
                comment: "Confirming an update of several paired Macs; the list names them",
            )
    }

    static func downloading(_ version: String) -> String {
        String(localized: "Downloading iGhostVT \(version)")
    }

    static func version(_ version: String) -> String {
        String(localized: "iGhostVT \(version)")
    }

    static func installing(_ version: String) -> String {
        String(localized: "Installing iGhostVT \(version)")
    }

    static func stoppedAnswering(_ device: String, installing version: String, keepsSessions: Bool) -> String {
        keepsSessions
            ? String(localized: "\(device) stopped answering while it installed iGhostVT \(version). It is most likely restarting iGhostVT.")
            : String(localized: "\(device) stopped answering while it installed iGhostVT \(version). It is most likely restarting iGhostVT; open new terminals once it is back.")
    }

    static func installed(_ version: String) -> String {
        String(localized: "iGhostVT \(version) Installed")
    }

    static func restarting(_ device: String, keepsSessions: Bool) -> String {
        keepsSessions
            ? String(localized: "\(device) is restarting iGhostVT.")
            : String(localized: "\(device) is restarting iGhostVT. Its terminals ended; open new ones once it is back.")
    }
}
