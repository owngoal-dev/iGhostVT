import Darwin
import Foundation
import XPC

/// `ighostvt-cli update [--check]`: drives `hostUpdate` on the Mac daemon and reports progress.
enum UpdateCommand {
    private static let deadline: TimeInterval = 15 * 60

    static func run(checkOnly: Bool) throws {
        let client = DaemonClient()
        try client.connect()
        defer { client.cancel() }
        var reply = try client.request(.hostUpdate) {
            xpc_dictionary_set_bool($0, checkOnly ? iGhostVTWireKey.updateCheck : iGhostVTWireKey.updateInstall, true)
        }
        var shown = ""
        let installed = DaemonClient.string(reply, iGhostVTWireKey.appVersion)
        let keepsSessions = xpc_dictionary_get_bool(reply, iGhostVTWireKey.updateKeepsSessions)
        let end = Date().addingTimeInterval(deadline)
        while true {
            let state = HostUpdateState(rawValue: DaemonClient.string(reply, iGhostVTWireKey.updateState) ?? "") ?? .failed
            let line = describe(state, reply)
            if line != shown {
                print(line)
                fflush(stdout)
                shown = line
            }
            var again: ((xpc_object_t) -> Void)?
            switch state {
            case .failed, .unsupported:
                exit(1)
            case .available where checkOnly, .upToDate, .installed:
                return
            case .available:
                // Trigger install if a prior check already found an update.
                again = { xpc_dictionary_set_bool($0, iGhostVTWireKey.updateInstall, true) }
            default:
                break
            }
            guard Date() < end else { throw CLIError.timedOut }
            usleep(500_000)
            do {
                reply = try client.request(.hostUpdate, again ?? { _ in })
            } catch {
                // After the swap the helper drops this connection; check disk version to confirm install.
                guard !checkOnly, let installed, let onDisk = bundleVersionOnDisk(), onDisk != installed else {
                    throw error
                }
                print("iGhostVT \(onDisk) is installed. \(aftermath(keepsSessions: keepsSessions))")
                return
            }
        }
    }

    /// Release id (`<version>-<build>`) of this bundle on disk, reflecting a completed swap.
    private static func bundleVersionOnDisk() -> String? {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let info = executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Info.plist")
        guard let data = FileManager.default.contents(atPath: info.path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return ReleaseVersion(info: plist)?.id
    }

    private static func aftermath(keepsSessions: Bool) -> String {
        keepsSessions
            ? "iGhostVT relaunches and its terminal helper takes the new version in place; every session on this Mac keeps running."
            : "iGhostVT relaunches and its terminal helper restarts, which ends every session on this Mac."
    }

    private static func describe(_ state: HostUpdateState, _ reply: xpc_object_t) -> String {
        let installed = DaemonClient.string(reply, iGhostVTWireKey.appVersion) ?? "?"
        let latest = DaemonClient.string(reply, iGhostVTWireKey.updateVersion) ?? "?"
        let message = DaemonClient.string(reply, iGhostVTWireKey.errorMessage)
        switch state {
        case .unsupported: return message ?? "This iGhostVT does not update itself."
        case .idle, .checking: return "Checking for updates…"
        case .upToDate: return "iGhostVT \(installed) is the latest version."
        case .available: return "iGhostVT \(latest) is available (installed: \(installed)). Run `ighostvt-cli update` to install it."
        case .downloading:
            let permille = min(xpc_dictionary_get_uint64(reply, iGhostVTWireKey.updateProgress), 1000)
            return "Downloading iGhostVT \(latest)… \(permille / 10)%"
        case .verifying: return "Checking the signature of iGhostVT \(latest)…"
        case .installing: return "Installing iGhostVT \(latest)…"
        case .installed:
            let keepsSessions = xpc_dictionary_get_bool(reply, iGhostVTWireKey.updateKeepsSessions)
            return "iGhostVT \(latest) is installed. \(aftermath(keepsSessions: keepsSessions))"
        case .failed: return message ?? "The update failed."
        }
    }
}
