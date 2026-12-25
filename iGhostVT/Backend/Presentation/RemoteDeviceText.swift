//
//  RemoteDeviceText.swift
//  iGhostVT
//

import Foundation

/// What the Remote Access pages say about this device, the devices allowed in and the ones it reaches.
@MainActor
enum RemoteDeviceText {
    /// Host-side error message, or nil when healthy.
    static func problem(_ model: RemoteAccessModel) -> String? {
        if model.status.isUnavailable {
            return String(localized: "Terminal helper is not running")
        }
        guard model.isEnabled, model.status.state == .failed else { return nil }
        return model.status.failureMessage ?? String(localized: "Unable to start")
    }

    static func lastSeenText(_ device: RemoteAccessStatus.Device) -> String {
        guard let lastSeen = device.lastSeen else {
            return String(localized: "Not connected yet")
        }
        let relative = RelativeDateTimeFormatter().localizedString(for: lastSeen, relativeTo: Date())
        return String.localizedStringWithFormat(
            NSLocalizedString("Connected %@", comment: "%@ is a relative time, such as “5 minutes ago”"),
            relative,
        )
    }

    static func whereabouts(
        of hostID: String,
        in directory: RemoteHostDirectory,
        sessions: RemoteSessionCatalog,
    ) -> String {
        if directory.isDiscovered(hostID) {
            return String(localized: "Nearby")
        }
        if directory.isAtRelay(hostID) {
            return String(localized: "Relay")
        }
        return RemoteSessionCatalog.statusText(sessions.listing(of: hostID)) ?? ""
    }

    static func emptyDirectoryMessage(hasRelay: Bool) -> String {
        hasRelay
            ? String(localized: "Devices on this network or at the relay with remote access on appear here.")
            : String(localized: "Devices on this network with remote access on appear here.")
    }

    static func confirmForget(
        _ host: PairedRemoteHost,
        in window: PlatformWindow?,
        onForget: @escaping () -> Void,
    ) {
        SystemAlert(
            title: "Forget “\(host.displayName)”?",
            message: "To connect again, pair it again.",
            actions: [
                AlertAction("Cancel", role: .cancel),
                AlertAction("Forget", role: .destructive, isDefault: true) {
                    PairedRemoteHostStore.remove(id: host.id)
                    onForget()
                },
            ],
        ).present(in: window)
    }
}

/// One line on how the relay is doing, for the settings on both platforms:
/// this device's registration while remote access is on, and whether the
/// relay answered the last time this device asked it for its hosts.
@MainActor
enum RelayStatusText {
    static func describe(
        _ status: RemoteAccessStatus,
        directory: RemoteHostDirectory
    ) -> (text: String, isProblem: Bool)? {
        if let problem = directory.relayProblem {
            switch problem {
            case let .version(relay):
                return (
                    String.localizedStringWithFormat(
                        NSLocalizedString(
                            "The relay runs protocol %1$lld, this device needs %2$lld. Update the relay or iGhostVT.",
                            comment: "Relay status; two protocol version numbers",
                        ),
                        relay,
                        RelayControl.protocolVersion,
                    ),
                    true
                )
            case .refused:
                return (String(localized: "The relay did not accept this configuration. Import the current one."), true)
            case .unreachable, .malformed:
                return (String(localized: "Unable to reach the relay"), true)
            }
        }
        guard status.isEnabled, status.relayFingerprint == RelayConfigurationStore.fingerprint else {
            return (String(localized: "Connected"), false)
        }
        switch status.relayState {
        case .registered:
            return (String(localized: "Connected, this device is reachable"), false)
        case .connecting, .off:
            return (String(localized: "Connecting…"), false)
        case .failed:
            return (String(localized: "Unable to reach the relay"), true)
        case .conflict:
            return (String(localized: "Another device is registered as this one"), true)
        case .versionMismatch:
            return (String(localized: "The relay runs another version. Update the relay or iGhostVT."), true)
        }
    }
}
