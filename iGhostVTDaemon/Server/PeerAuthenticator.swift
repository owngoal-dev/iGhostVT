import Darwin
import os
import XPC

#if os(macOS)
    import Foundation
    import Security
#endif

/// Authenticates Mach service peers from their kernel audit token.
/// Device policy: client entitlement + root/mobile uid + root-owned installed path.
/// macOS policy: same uid + code-signing requirement via `MacPeerPolicy` (Catalyst cannot carry client entitlements).
final class PeerAuthenticator {
    private static let mobileUserID: UInt32 = 501

    private lazy var installedClientPaths = resolveInstalledClientPaths()
    private let bundleMirrorVerifier: BundleMirrorVerifier

    init(bundleMirrorVerifier: BundleMirrorVerifier = BundleMirrorVerifier()) {
        self.bundleMirrorVerifier = bundleMirrorVerifier
    }

    struct Admission {
        var pid: Int32
        var isRemoteHelper = false
        var isMCPServer = false
        var isApp = false
        var mayReloadHelpers = false
    }

    var remoteHelper: (() -> (pid: pid_t, path: String)?)?
    var mcpServer: (() -> (pid: pid_t, path: String)?)?

    private static func isAppExecutable(_ path: String) -> Bool {
        path.hasSuffix("/iGhostVT")
    }

    func authenticate(_ connection: xpc_connection_t) -> Admission? {
        var token = audit_token_t()
        ighostvtXPCConnectionGetAuditToken(connection, &token)
        // `audit_token_to_pid`/`audit_token_to_euid` macros are unsurfaced in Swift: val.5 = pid, val.1 = euid.
        let pid = Int32(bitPattern: token.val.5)
        let uid = token.val.1
        guard pid > 1 else {
            deny(pid, "implausible pid \(pid)")
            return nil
        }

        // Daemon children carry no client entitlement; admit by live pid (unreusable until reaped) + canonical path.
        if let helper = remoteHelper?(), helper.pid > 0, pid == helper.pid {
            return verifyChild(pid, expectedPath: helper.path, label: "remote helper")
                ? Admission(pid: pid, isRemoteHelper: true) : nil
        }
        if let server = mcpServer?(), server.pid > 0, pid == server.pid {
            return verifyChild(pid, expectedPath: server.path, label: "MCP server")
                ? Admission(pid: pid, isMCPServer: true) : nil
        }

        #if os(macOS)
            guard uid == getuid() else {
                deny(pid, "uid \(uid) is not the agent's own user")
                return nil
            }
            guard let clientPath = RuntimeEnvironment.executablePath(pid: pid) else {
                deny(pid, "executable path unreadable")
                return nil
            }
            guard let verdict = MacPeerPolicy.shared.judge(clientPath: clientPath, token: &token) else {
                let isApp = Self.isAppExecutable(clientPath)
                return Admission(pid: pid, isApp: isApp, mayReloadHelpers: isApp)
            }
            deny(pid, verdict)
            return nil
        #else
            guard uid == 0 || uid == Self.mobileUserID else {
                deny(pid, "uid \(uid)")
                return nil
            }
            guard let clientPath = RuntimeEnvironment.executablePath(pid: pid) else {
                deny(pid, "executable path unreadable")
                return nil
            }
            guard hasClientEntitlement(token: &token) else {
                deny(pid, "missing client entitlement")
                return nil
            }

            if DevicePeerPolicy.matchClient(
                clientPath: clientPath,
                installedClientPaths: installedClientPaths,
                mirrorVerifier: bundleMirrorVerifier,
                logCandidateFailure: { installedPath in
                    DaemonFileLog.log("peer \(pid): candidate \(installedPath) failed the root-owned check")
                },
            ) != nil {
                return Admission(pid: pid, isApp: Self.isAppExecutable(clientPath), mayReloadHelpers: uid == 0)
            }
            deny(
                pid,
                "\(clientPath) is not the installed client "
                    + "(expected \(installedClientPaths.joined(separator: ", ")))",
            )
            return nil
        #endif
    }

    private func verifyChild(_ pid: Int32, expectedPath: String, label: String) -> Bool {
        guard let clientPath = RuntimeEnvironment.executablePath(pid: pid),
              let expected = RuntimeEnvironment.canonicalPath(expectedPath),
              clientPath == expected
        else {
            deny(pid, "the \(label)'s pid with another executable")
            return false
        }
        return true
    }

    private func deny(_ pid: Int32, _ reason: String) {
        DaemonLog.server.error("peer \(pid) denied: \(reason, privacy: .public)")
        DaemonFileLog.log("peer \(pid) denied: \(reason)")
    }

    private func resolveInstalledClientPaths() -> [String] {
        iGhostVTProtocol.clientPaths.compactMap {
            RuntimeEnvironment.canonicalPath(RuntimeEnvironment.resolve(RuntimeEnvironment.bootstrapPath($0)))
        }
    }

    private func hasClientEntitlement(token: inout audit_token_t) -> Bool {
        let value = iGhostVTProtocol.clientEntitlement.withCString {
            ighostvtXPCCopyEntitlement($0, &token)
        }
        return value.map { xpc_get_type($0) == iGhostVTXPC.typeBool && xpc_bool_get_value($0) } ?? false
    }
}

/// A device's package is root's to install: what only root can write, at the paths this daemon runs from, is taken.
enum DevicePeerPolicy {
    enum ClientMatch: Equatable {
        case installed
        case containerMirror
    }

    static func isRootOwnedExecutable(_ path: String) -> Bool {
        isOwnedExecutable(path, owner: 0)
    }

    static func isOwnedExecutable(_ path: String, owner: uid_t) -> Bool {
        var metadata = stat()
        guard stat(path, &metadata) == 0 else { return false }
        return metadata.st_uid == owner
            && metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
            && metadata.st_mode & mode_t(S_IXUSR) != 0
            && metadata.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0
    }

    /// Admits an exact installed client executable on the fast path; falls back to verifying a
    /// whole-bundle container mirror of the installed `.app` only when the fast path misses.
    static func matchClient(
        clientPath: String,
        installedClientPaths: [String],
        mirrorVerifier: BundleMirrorVerifier,
        trustedOwner: uid_t = 0,
        logCandidateFailure: ((String) -> Void)? = nil,
    ) -> ClientMatch? {
        var installedAppExecutable: String?
        for installedPath in installedClientPaths {
            guard isOwnedExecutable(installedPath, owner: trustedOwner) else {
                logCandidateFailure?(installedPath)
                continue
            }
            if clientPath == installedPath {
                return .installed
            }
            if installedPath.hasSuffix("/iGhostVT.app/iGhostVT") {
                installedAppExecutable = installedPath
            }
        }
        guard let installedAppExecutable,
              mirrorVerifier.verifyContainerClient(
                  clientPath: clientPath,
                  installedExecutablePath: installedAppExecutable,
              )
        else { return nil }
        return .containerMirror
    }

    /// Returns `nil` when accepted, or the refusal.
    static func judgeReload(daemonPath: String, helperPath: String) -> String? {
        [daemonPath, helperPath].first { !isRootOwnedExecutable($0) }
            .map { "\($0) is not an executable that only root can write" }
    }

    static func judgeRunning(_ pid: pid_t, helperPath: String) -> String? {
        guard let running = RuntimeEnvironment.executablePath(pid: pid),
              running == RuntimeEnvironment.canonicalPath(helperPath)
        else { return "pid \(pid) does not run \(helperPath)" }
        return nil
    }
}

#if os(macOS)

    /// Validates macOS peers against `SecCodeCopyGuestWithAttributes`: same Apple Developer ID team when signed,
    /// or exact `Contents/MacOS` sibling path when ad-hoc signed.
    final class MacPeerPolicy {
        private struct Client {
            let identifier: String
            let executableName: String
        }

        private struct Admission {
            let requirement: SecRequirement
            let siblingPath: String?
        }

        static let shared = MacPeerPolicy()

        // Signing identifiers must stay in sync with `Scripts/package-mac.sh`.
        private static let app = Client(identifier: "wiki.qaq.iGhostVT", executableName: "iGhostVT")
        private static let clients = [
            app,
            Client(identifier: "wiki.qaq.ighostvt-cli", executableName: "ighostvt-cli"),
        ]

        private let isAdHocSigned: Bool
        private let admissions: [Admission]
        /// Read at startup: the bundle on disk may change later.
        private let team: String?

        private init() {
            let team = Self.ownTeamIdentifier()
            self.team = team
            isAdHocSigned = team == nil

            var built: [Admission] = []
            for client in Self.clients {
                let text = if let team {
                    "identifier \"\(client.identifier)\" and anchor apple generic "
                        + "and certificate leaf[subject.OU] = \"\(team)\""
                } else {
                    "identifier \"\(client.identifier)\""
                }
                var compiled: SecRequirement?
                guard SecRequirementCreateWithString(text as CFString, [], &compiled) == errSecSuccess,
                      let compiled
                else {
                    DaemonFileLog.log("mac peer policy: could not compile requirement '\(text)'")
                    continue
                }
                let sibling = Self.ownSiblingPath(named: client.executableName)
                built.append(Admission(requirement: compiled, siblingPath: sibling))
                DaemonFileLog.log(
                    "mac peer policy: requirement '\(text)'"
                        + (team == nil ? ", sibling \(sibling ?? "unresolved")" : ""),
                )
            }
            admissions = built
        }

        /// Returns `nil` when accepted, or the denial reason.
        func judge(clientPath: String, token: inout audit_token_t) -> String? {
            #if DEBUG
                // `make mac-run` builds the Catalyst app and CLI in DerivedData without a shared bundle/team.
                if clientPath.hasSuffix("/iGhostVT.app/Contents/MacOS/iGhostVT")
                    || clientPath.hasSuffix("/iGhostVT.app/Contents/MacOS/ighostvt-cli")
                    || clientPath == RuntimeEnvironment.siblingPath("ighostvt-cli")
                {
                    return nil
                }
            #endif

            guard !admissions.isEmpty else {
                return "no code-signing requirement could be compiled"
            }
            guard let code = Self.copyCode(token: &token) else {
                return "the kernel named no code for the caller's audit token"
            }
            var lastStatus: OSStatus = errSecSuccess
            for admission in admissions {
                let status = SecCodeCheckValidity(code, [], admission.requirement)
                guard status == errSecSuccess else {
                    lastStatus = status
                    continue
                }
                guard isAdHocSigned else { return nil }
                guard let siblingPath = admission.siblingPath else {
                    return "this daemon is ad-hoc signed and is not inside an app bundle"
                }
                guard clientPath == siblingPath else {
                    return "\(clientPath) is ad-hoc signed and is not \(siblingPath)"
                }
                return nil
            }
            return "the code signature matches no shipped client (last OSStatus \(lastStatus))"
        }

        private static func copyCode(token: inout audit_token_t) -> SecCode? {
            let tokenData = withUnsafeBytes(of: token) { Data($0) } as CFData
            let attributes = [kSecGuestAttributeAudit: tokenData] as CFDictionary
            var code: SecCode?
            guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess else {
                return nil
            }
            return code
        }

        // MARK: - Reload

        func judgeReload(daemonPath: String, helperPath: String, notOlderThan floor: ReleaseVersion?) -> String? {
            guard let team else { return Self.unsignedVerdict }
            return Self.judgeInstalled(daemonPath: daemonPath, helperPath: helperPath, team: team, notOlderThan: floor)
        }

        func judgeRunning(_ pid: pid_t) -> String? {
            guard let team else { return Self.unsignedVerdict }
            return Self.judgeRunning(pid, team: team)
        }

        private static var unsignedVerdict: String? {
            #if DEBUG
                nil
            #else
                "this copy has no Developer ID signature to hold another against"
            #endif
        }

        static func bundlePath(holding executablePath: String) -> String? {
            guard let range = executablePath.range(of: "/Contents/MacOS/", options: .backwards) else { return nil }
            let bundle = String(executablePath[..<range.lowerBound])
            return bundle.hasSuffix(".app") ? bundle : nil
        }

        static func bundleVersion(holding executablePath: String) -> ReleaseVersion? {
            guard let bundle = bundlePath(holding: executablePath) else { return nil }
            return ReleaseVersion(info: NSDictionary(contentsOfFile: bundle + "/Contents/Info.plist") as? [String: Any])
        }

        static func judgeInstalled(
            daemonPath: String,
            helperPath: String,
            team: String,
            notOlderThan floor: ReleaseVersion?,
        ) -> String? {
            guard let bundle = bundlePath(holding: daemonPath), helperPath.hasPrefix(bundle + "/Contents/MacOS/") else {
                return "\(daemonPath) and \(helperPath) are not in one app bundle"
            }
            let developerID = developerIDRequirement(team: team)
            let notarizedApp = "\(developerID) and identifier \"\(app.identifier)\" and notarized"
            for (path, wanted) in [(bundle, notarizedApp), (daemonPath, developerID), (helperPath, developerID)] {
                var code: SecStaticCode?
                var requirement: SecRequirement?
                guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
                      SecRequirementCreateWithString(wanted as CFString, [], &requirement) == errSecSuccess, let requirement
                else { return "the signature of \(path) could not be read" }
                // `kSecCSNoNetworkAccess` (1 << 29): verify stapled notarization locally without blocking `controlQueue` on OCSP.
                let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode | (1 << 29))
                let status = SecStaticCodeCheckValidity(code, flags, requirement)
                guard status == errSecSuccess else {
                    return "\(path) is not an intact, notarized iGhostVT of team \(team) (OSStatus \(status))"
                }
            }
            guard let floor, let installed = bundleVersion(holding: daemonPath) else {
                return "the version installed, or the one running, is unknown"
            }
            guard installed >= floor else {
                return "iGhostVT \(installed) is older than the \(floor) running"
            }
            return nil
        }

        static func judgeRunning(_ pid: pid_t, team: String) -> String? {
            let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
            var code: SecCode?
            var requirement: SecRequirement?
            guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
                  SecRequirementCreateWithString(developerIDRequirement(team: team) as CFString, [], &requirement) == errSecSuccess,
                  let requirement
            else { return "the kernel named no code for pid \(pid)" }
            let status = SecCodeCheckValidity(code, [], requirement)
            return status == errSecSuccess ? nil : "pid \(pid) does not run team \(team)'s code (OSStatus \(status))"
        }

        // Must stay in sync with `MacUpdater.verify`.
        private static func developerIDRequirement(team: String) -> String {
            "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists "
                + "and certificate leaf[subject.OU] = \"\(team)\""
        }

        private static func ownTeamIdentifier() -> String? {
            var code: SecCode?
            guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
            var staticCode: SecStaticCode?
            guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
                  let staticCode
            else { return nil }
            var information: CFDictionary?
            guard SecCodeCopySigningInformation(
                staticCode,
                SecCSFlags(rawValue: kSecCSSigningInformation),
                &information,
            ) == errSecSuccess,
                let entries = information as? [String: Any]
            else { return nil }
            return entries[kSecCodeInfoTeamIdentifier as String] as? String
        }

        private static func ownSiblingPath(named name: String) -> String? {
            guard let path = RuntimeEnvironment.siblingPath(name),
                  path.hasSuffix("/Contents/MacOS/" + name)
            else { return nil }
            return RuntimeEnvironment.canonicalPath(path)
        }
    }

#endif
