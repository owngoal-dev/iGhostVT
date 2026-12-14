import Foundation

/// What a device says when it cannot connect to another's iGhostVT version.
enum RemoteVersionText {
    /// `theirs`: the version a refusal reported (`RemoteRelease.refusal(of:)`
    /// or a host's `appVersion`). `name` nil: "the other device".
    static func mismatch(theirs: String, name: String?) -> String {
        switch (RemoteRelease.shortfall(reported: theirs), name) {
        case let (.theirs(needed), name?):
            String.localizedStringWithFormat(
                NSLocalizedString(
                    "“%1$@” needs iGhostVT %2$@ or later.",
                    comment: "%1$@ is the other device, %2$@ the oldest version this device connects to",
                ),
                name,
                needed.name,
            )
        case let (.theirs(needed), nil):
            String.localizedStringWithFormat(
                NSLocalizedString(
                    "The other device needs iGhostVT %@ or later.",
                    comment: "%@ is the oldest version this device connects to",
                ),
                needed.name,
            )
        case let (.ours(needed), name?):
            String.localizedStringWithFormat(
                NSLocalizedString(
                    "This device needs iGhostVT %1$@ or later to connect to “%2$@”.",
                    comment: "%1$@ is the version the other device runs, %2$@ that device",
                ),
                needed.name,
                name,
            )
        case let (.ours(needed), nil):
            String.localizedStringWithFormat(
                NSLocalizedString(
                    "This device needs iGhostVT %@ or later to connect.",
                    comment: "%@ is the version the other device runs",
                ),
                needed.name,
            )
        }
    }

    /// The short form a list row shows under a device that cannot connect.
    static func needsUpdate(theirs: String) -> String {
        switch RemoteRelease.shortfall(reported: theirs) {
        case let .theirs(needed):
            String.localizedStringWithFormat(
                NSLocalizedString(
                    "Needs iGhostVT %@ or later",
                    comment: "Under a device too old to connect; %@ is the oldest version this device connects to",
                ),
                needed.name,
            )
        case let .ours(needed):
            String.localizedStringWithFormat(
                NSLocalizedString(
                    "This device needs iGhostVT %@ or later",
                    comment: "Under a device too new to connect; %@ is the version it runs",
                ),
                needed.name,
            )
        }
    }
}
