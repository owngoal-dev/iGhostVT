import Foundation

/// User-facing release-line version mismatch strings.
enum RemoteVersionText {
    /// `theirs` empty: a device older than the rule, which does not say.
    /// `name` nil: "the other device".
    static func mismatch(theirs: String, name: String?) -> String {
        let ours = RemoteAccess.lineDescription(RemoteAccess.appVersion)
        let theirs = theirs.isEmpty ? theirs : RemoteAccess.lineDescription(theirs)
        return theirs.isEmpty
            ? EditionText.olderVersion(on: name, ours: ours)
            : EditionText.otherVersion(theirs, on: name, ours: ours)
    }

    /// The short form a list row shows under a device that cannot connect.
    static func needsUpdate(theirs: String) -> String {
        if theirs.isEmpty {
            return String(localized: "Needs update: older version")
        }
        return String.localizedStringWithFormat(
            NSLocalizedString(
                "Needs update: %1$@ there, %2$@ here",
                comment: "Under a device whose version differs; %1$@ its version, %2$@ this device's",
            ),
            RemoteAccess.lineDescription(theirs),
            RemoteAccess.lineDescription(RemoteAccess.appVersion),
        )
    }
}
