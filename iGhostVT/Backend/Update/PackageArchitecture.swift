//
//  PackageArchitecture.swift
//  iGhostVT
//

import CommonCrypto
import Darwin
import Foundation

/// Detects the Debian package architecture (`iphoneos-arm64` for rootless, `iphoneos-arm64e` for roothide)
/// from the running app bundle path, including a root-owned container copy mirroring the rootless bundle.
enum PackageArchitecture {
    static let defaultRootlessPrefix = "/var/jb"
    static let defaultContainerAppsRoot = "/private/var/containers/Bundle/Application"

    private static let appBundleName = "iGhostVT.app"
    private static let appExecutableName = "iGhostVT"
    private static let infoPlistName = "Info.plist"
    private static let hashChunkByteCount = 64 * 1024

    static func detect(
        bundlePath: String,
        rootlessPrefix: String,
        containerAppsRoot: String = defaultContainerAppsRoot,
        trustedOwner: uid_t = 0,
    ) -> String? {
        guard let bundle = canonicalPath(bundlePath) else { return nil }
        let rootlessBootstrap = canonicalPath(rootlessPrefix)

        if let rootlessBootstrap, bundle.hasPrefix(rootlessBootstrap + "/") {
            return "iphoneos-arm64"
        }

        let folder = deletingLastPathComponent(bundle)
        if lastPathComponent(folder) == "Applications", folder != "/Applications" {
            return "iphoneos-arm64e"
        }

        guard let rootlessBootstrap,
              isTrustedContainerCopy(
                  rawBundlePath: bundlePath,
                  canonicalBundlePath: bundle,
                  rootlessBootstrap: rootlessBootstrap,
                  containerAppsRoot: containerAppsRoot,
                  trustedOwner: trustedOwner,
              )
        else { return nil }

        return "iphoneos-arm64"
    }

    /// Where the package put its files: `rootlessPrefix`, or the jbroot under roothide.
    static func installRoot(
        bundlePath: String,
        rootlessPrefix: String,
        containerAppsRoot: String = defaultContainerAppsRoot,
        trustedOwner: uid_t = 0,
    ) -> String? {
        switch detect(
            bundlePath: bundlePath,
            rootlessPrefix: rootlessPrefix,
            containerAppsRoot: containerAppsRoot,
            trustedOwner: trustedOwner,
        ) {
        case "iphoneos-arm64":
            rootlessPrefix
        case "iphoneos-arm64e":
            canonicalPath(bundlePath).map { deletingLastPathComponent(deletingLastPathComponent($0)) }
        default:
            nil
        }
    }

    private static func isTrustedContainerCopy(
        rawBundlePath: String,
        canonicalBundlePath: String,
        rootlessBootstrap: String,
        containerAppsRoot: String,
        trustedOwner: uid_t,
    ) -> Bool {
        let trimmedBundlePath = trimTrailingSlashes(rawBundlePath)
        guard hasCleanAbsolutePath(trimmedBundlePath) else { return false }

        let rawRoot = trimTrailingSlashes(containerAppsRoot)
        guard let resolvedRoot = canonicalPath(rawRoot) else { return false }
        let canonicalRoot = trimTrailingSlashes(resolvedRoot)

        let suffix = "/\(appBundleName)"
        guard let uuidComponent = extractUUIDComponent(from: canonicalBundlePath, under: canonicalRoot, suffix: suffix),
              isValidUUID(uuidComponent),
              trimmedBundlePath.hasSuffix("/\(uuidComponent)\(suffix)")
        else { return false }

        let uuidDirectory = joinPath(canonicalRoot, uuidComponent)
        var uuidStat = stat()
        guard lstat(uuidDirectory, &uuidStat) == 0,
              uuidStat.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        else { return false }

        let expectedBundle = "\(uuidDirectory)\(suffix)"
        guard canonicalBundlePath == expectedBundle else { return false }

        let installedBundle = "\(trimTrailingSlashes(rootlessBootstrap))/Applications/\(appBundleName)"
        guard isTrustedDirectory(installedBundle, trustedOwner: trustedOwner),
              isTrustedDirectory(expectedBundle, trustedOwner: trustedOwner)
        else { return false }

        guard filesMatch(
            "\(installedBundle)/\(appExecutableName)",
            "\(expectedBundle)/\(appExecutableName)",
            requireExecutable: true,
            trustedOwner: trustedOwner,
        ) else { return false }

        let installedInfo = "\(installedBundle)/\(infoPlistName)"
        let containerInfo = "\(expectedBundle)/\(infoPlistName)"
        var installedInfoStat = stat()
        var containerInfoStat = stat()
        let hasInstalledInfo = lstat(installedInfo, &installedInfoStat) == 0
        let hasContainerInfo = lstat(containerInfo, &containerInfoStat) == 0
        if hasInstalledInfo || hasContainerInfo {
            guard hasInstalledInfo, hasContainerInfo,
                  filesMatch(
                      installedInfo,
                      containerInfo,
                      requireExecutable: false,
                      trustedOwner: trustedOwner,
                  )
            else { return false }
        }

        return true
    }

    private static func isTrustedDirectory(_ path: String, trustedOwner: uid_t) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            && info.st_uid == trustedOwner
            && info.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0
    }

    private static func filesMatch(
        _ lhsPath: String,
        _ rhsPath: String,
        requireExecutable: Bool,
        trustedOwner: uid_t,
    ) -> Bool {
        guard let lhsInfo = trustedRegularFileStat(lhsPath, requireExecutable: requireExecutable, trustedOwner: trustedOwner),
              let rhsInfo = trustedRegularFileStat(rhsPath, requireExecutable: requireExecutable, trustedOwner: trustedOwner),
              lhsInfo.st_size == rhsInfo.st_size,
              let lhsDigest = sha256(of: lhsPath, expected: lhsInfo, trustedOwner: trustedOwner),
              let rhsDigest = sha256(of: rhsPath, expected: rhsInfo, trustedOwner: trustedOwner)
        else { return false }
        return lhsDigest == rhsDigest
    }

    private static func trustedRegularFileStat(
        _ path: String,
        requireExecutable: Bool,
        trustedOwner: uid_t,
    ) -> stat? {
        var info = stat()
        guard lstat(path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == trustedOwner,
              info.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0,
              !requireExecutable || info.st_mode & mode_t(S_IXUSR) != 0
        else { return nil }
        return info
    }

    private static func sha256(of path: String, expected: stat, trustedOwner: uid_t) -> [UInt8]? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == trustedOwner,
              info.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0,
              info.st_dev == expected.st_dev,
              info.st_ino == expected.st_ino,
              info.st_size == expected.st_size
        else { return nil }

        var context = CC_SHA256_CTX()
        CC_SHA256_Init(&context)

        var buffer = [UInt8](repeating: 0, count: hashChunkByteCount)
        var totalRead: off_t = 0
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                while true {
                    let n = read(fd, base, raw.count)
                    if n < 0, errno == EINTR { continue }
                    return n
                }
            }
            if count < 0 { return nil }
            if count == 0 { break }
            totalRead += off_t(count)
            guard totalRead <= expected.st_size else { return nil }
            buffer.withUnsafeBytes { raw in
                _ = CC_SHA256_Update(&context, raw.baseAddress, CC_LONG(count))
            }
        }
        guard totalRead == expected.st_size else { return nil }

        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        digest.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            _ = CC_SHA256_Final(base, &context)
        }
        return digest
    }

    private static func isValidUUID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 36 else { return false }
        for (index, byte) in bytes.enumerated() {
            if index == 8 || index == 13 || index == 18 || index == 23 {
                guard byte == UInt8(ascii: "-") else { return false }
            } else {
                let isHex = (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                    || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f"))
                    || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "F"))
                guard isHex else { return false }
            }
        }
        return true
    }

    private static func hasCleanAbsolutePath(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let rest = path.dropFirst()
        guard !rest.isEmpty else { return false }
        for component in rest.split(separator: "/", omittingEmptySubsequences: false) {
            if component.isEmpty || component == "." || component == ".." {
                return false
            }
        }
        return true
    }

    private static func extractUUIDComponent(from path: String, under root: String, suffix: String) -> String? {
        let trimmed = trimTrailingSlashes(path)
        let prefix = root == "/" ? "/" : "\(root)/"
        guard trimmed.hasPrefix(prefix), trimmed.hasSuffix(suffix) else { return nil }
        let start = trimmed.index(trimmed.startIndex, offsetBy: prefix.count)
        let end = trimmed.index(trimmed.endIndex, offsetBy: -suffix.count)
        guard start < end else { return nil }
        return String(trimmed[start ..< end])
    }

    private static func trimTrailingSlashes(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private static func joinPath(_ base: String, _ component: String) -> String {
        base == "/" ? "/\(component)" : "\(base)/\(component)"
    }

    private static func deletingLastPathComponent(_ path: String) -> String {
        let trimmed = trimTrailingSlashes(path)
        guard let slash = trimmed.lastIndex(of: "/") else { return "" }
        if slash == trimmed.startIndex { return "/" }
        return String(trimmed[..<slash])
    }

    private static func lastPathComponent(_ path: String) -> String {
        let trimmed = trimTrailingSlashes(path)
        if trimmed == "/" { return "/" }
        guard let slash = trimmed.lastIndex(of: "/") else { return trimmed }
        return String(trimmed[trimmed.index(after: slash)...])
    }

    private static func canonicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
    extension PackageArchitecture {
        /// Nil when the app did not come from a package, as in the Simulator.
        static let installRoot = installRoot(
            bundlePath: Bundle.main.bundlePath,
            rootlessPrefix: defaultRootlessPrefix,
        )

        /// The app's folder in the home its shells have, where other programs look. `FileManager` may answer with the
        /// app's data container.
        static let sharedFolder: URL = {
            let home = switch installRoot {
            case nil: NSHomeDirectory()
            case defaultRootlessPrefix?: "/var/mobile"
            case let jbroot?: jbroot + "/var/mobile"
            }
            return URL(fileURLWithPath: home + "/Library/Application Support/iGhostVT", isDirectory: true)
        }()
    }
#endif
