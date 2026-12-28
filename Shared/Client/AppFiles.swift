import CoreFoundation
import Darwin
import Foundation

/// The app's files and preferences as its command-line helpers read them (paired hosts, relay config, device identity).
/// Uses Application Support on macOS and the bootstrap's mobile home on iOS.
enum AppFiles {
    /// The app's preferences domain, which `RemoteDeviceIdentity` writes.
    private static let preferencesDomain = "wiki.qaq.iGhostVT" as CFString

    static var pairedHostsURL: URL {
        URL(fileURLWithPath: applicationSupport + "/" + PairedHostFile.fileName)
    }

    static let maximumRelayFileByteCount = 64 * 1024

    static var relayPath: String {
        #if os(macOS)
            home + "/Library/Application Support/" + RelayConfiguration.macStoreSubpath
        #else
            applicationSupport + "/Relay.vtrpsc"
        #endif
    }

    private static var applicationSupport: String {
        #if os(macOS)
            return home + "/Library/Application Support/iGhostVT"
        #else
            return home + "/Library/Application Support"
        #endif
    }

    /// Account home rather than `$HOME` (which `sudo -u` may leave as the caller's).
    static var home: String {
        #if os(macOS)
            return getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } }
                ?? NSHomeDirectory()
        #else
            // `<root>/Applications/iGhostVT.app/ighostvt-cli`, the
            // `/usr/bin` symlink resolved, or `<root>/usr/libexec/ighostvt-mcp`:
            // `<root>` is the jbroot under roothide and what `/var/jb`
            // resolves to under rootless. Never `argv[0]`: from a shell that
            // is the bare name typed, or a path only a roothide shell sees.
            let executable = URL(fileURLWithPath: Bundle.main.executablePath ?? "").resolvingSymlinksInPath()
            let root = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let rootless = URL(fileURLWithPath: "/var/jb").resolvingSymlinksInPath()
            if root.standardizedFileURL.path == rootless.standardizedFileURL.path {
                return "/var/mobile"
            }
            return root.appendingPathComponent("var/mobile").path
        #endif
    }

    static func relay() -> RelayConfiguration? {
        guard let data = FileManager.default.contents(atPath: relayPath),
              data.count <= maximumRelayFileByteCount
        else { return nil }
        return try? RelayConfiguration(data: data)
    }

    static func deviceID() -> String {
        if let id = preference("Remote.deviceID") {
            return id
        }
        if let id = PairedHostFile.read(at: pairedHostsURL).hosts.first?.deviceID {
            return id
        }
        let made = UUID().uuidString
        CFPreferencesSetAppValue("Remote.deviceID" as CFString, made as CFString, preferencesDomain)
        CFPreferencesAppSynchronize(preferencesDomain)
        return made
    }

    /// Nil when unset so a hello leaves the host's stored name for this device intact.
    static func deviceName() -> String? {
        preference("Remote.deviceName") ?? preference("Remote.systemDeviceName")
    }

    static func ownHostID() -> String? {
        preference("Remote.ownHostID")
    }

    private static func preference(_ key: String) -> String? {
        (CFPreferencesCopyAppValue(key as CFString, preferencesDomain) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Remote access uses the app user's keys, never root's.
    static func requireUser() throws {
        guard getuid() != 0 else { throw CLIError.remoteAsRoot }
    }
}

/// Resolves a host selector by exact id, name, address, or >=4-char id prefix.
enum HostSelector {
    static func resolve(_ selector: String, in hosts: [PairedRemoteHost]) throws -> PairedRemoteHost {
        guard !hosts.isEmpty else { throw CLIError.noPairedHosts }
        return try resolve(
            selector,
            in: hosts,
            id: \.id,
            name: \.displayName,
            alternateName: \.name,
            address: \.lastAddress,
            notFound: { .hostNotPaired(selector) },
        )
    }

    static func resolve<Host>(
        _ selector: String,
        in hosts: [Host],
        id: (Host) -> String,
        name: (Host) -> String,
        alternateName: ((Host) -> String)? = nil,
        address: (Host) -> String?,
        notFound: () -> CLIError,
    ) throws -> Host {
        let wanted = selector.lowercased()
        func match(_ predicate: (Host) -> Bool) throws -> Host? {
            let matches = hosts.filter(predicate)
            if matches.count == 1 {
                return matches[0]
            }
            if matches.count > 1 {
                throw CLIError.hostAmbiguous(selector, matches.map { "\(name($0)) (\(id($0)))" })
            }
            return nil
        }
        if let hit = try match({ id($0).lowercased() == wanted }) {
            return hit
        }
        if let hit = try match({ name($0).lowercased() == wanted || alternateName?($0).lowercased() == wanted }) {
            return hit
        }
        if let hit = try match({ address($0) == selector }) {
            return hit
        }
        if wanted.count >= 4, let hit = try match({ id($0).lowercased().hasPrefix(wanted) }) {
            return hit
        }
        throw notFound()
    }
}
