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
            let state = HostUpdateState(rawValue: DaemonClient.string(reply, iGhostVTWireKey.updateState) ?? "")
                ?? .failed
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

    /// `ighostvt-cli update --keep-sessions`: a device's package runs it once it has installed a version.
    static func keepSessions() throws {
        #if os(macOS)
            throw CLIError.usage(
                "update --keep-sessions is for a device's package. A Mac update keeps its sessions by itself."
            )
        #else
            guard geteuid() == 0 else {
                throw CLIError.usage(
                    "update --keep-sessions is run as root, by the package that installed this version."
                )
            }
            let held = try heldSessionCount()
            guard held > 0 else {
                throw CLIError.sessionsNotKept("The terminal helper holds no session, so there is none to keep.")
            }
            var hasReloaded = false
            for _ in 0 ..< reloadRounds {
                let isUnderWay = try DaemonClient.withConnection { client in
                    client.requestTimeout = reloadTimeout
                    return try xpc_dictionary_get_bool(client.request(.reloadHelpers), iGhostVTWireKey.reloading)
                }
                guard isUnderWay else {
                    let kept = try heldSessionCount()
                    guard kept > 0 else { break }
                    print(
                        "The terminal helper \(hasReloaded ? "took" : "already runs") the installed version; "
                            + "\(kept) of \(held) session(s) keep running.",
                    )
                    return
                }
                hasReloaded = true
                guard helperAnswers(within: reloadTimeout) else { break }
            }
            throw CLIError.sessionsNotKept(
                "The terminal helper did not come back on the installed version with its sessions."
            )
        #endif
    }

    #if !os(macOS)
        private static let reloadTimeout: TimeInterval = 20
        private static let reloadRounds = 3

        private static func heldSessionCount() throws -> Int {
            try DaemonClient.withConnection {
                try DaemonClient.sessions(in: $0.request(.listSessions)).count
            }
        }

        private static func helperAnswers(within seconds: TimeInterval) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if (try? heldSessionCount()) != nil { return true }
                usleep(250_000)
            }
            return false
        }
    #endif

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
            ? "iGhostVT relaunches and asks its terminal helper to take the new version in place; the sessions on this Mac keep running unless it cannot."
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
        case .available:
            return "iGhostVT \(latest) is available (installed: \(installed)). Run `ighostvt-cli update` to install it."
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
