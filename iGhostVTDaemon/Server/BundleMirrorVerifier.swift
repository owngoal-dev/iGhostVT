import CommonCrypto
import Darwin
import os

/// Verifies that an app bundle launched from a container directory is an exact, trusted-owner mirror
/// of the installed `.app` bundle, caching tree metadata snapshots across connections.
final class BundleMirrorVerifier {
    static let defaultContainerAppsRoot = "/private/var/containers/Bundle/Application"

    private static let appBundleName = "iGhostVT.app"
    private static let appExecutableName = "iGhostVT"
    private static let appExecutableSuffix = "/\(appBundleName)/\(appExecutableName)"
    private static let hashChunkByteCount = 64 * 1024
    private static let maximumTreeDepth = 64
    private static let maximumTreeEntries = 16_384
    private static let maximumCacheEntries = 4

    private struct CacheKey: Hashable {
        let installedBundlePath: String
        let containerBundlePath: String
    }

    private struct CachedVerification: Equatable {
        let installed: [EntryMetadata]
        let container: [EntryMetadata]
    }

    private enum EntryKind: Equatable {
        case directory
        case regularFile
        case symlink
    }

    private struct EntryMetadata: Equatable {
        let relativePath: String
        let kind: EntryKind
        let dev: dev_t
        let ino: ino_t
        let mode: mode_t
        let size: off_t
        let mtimeSec: time_t
        let mtimeNsec: Int
        let ctimeSec: time_t
        let ctimeNsec: Int
        let symlinkTarget: String?

        init(relativePath: String, kind: EntryKind, statInfo: stat, symlinkTarget: String?) {
            self.relativePath = relativePath
            self.kind = kind
            dev = statInfo.st_dev
            ino = statInfo.st_ino
            mode = statInfo.st_mode
            size = statInfo.st_size
            mtimeSec = statInfo.st_mtimespec.tv_sec
            mtimeNsec = statInfo.st_mtimespec.tv_nsec
            ctimeSec = statInfo.st_ctimespec.tv_sec
            ctimeNsec = statInfo.st_ctimespec.tv_nsec
            self.symlinkTarget = symlinkTarget
        }
    }

    let trustedOwner: uid_t
    let containerAppsRoot: String

    private let cacheLock: UnsafeMutablePointer<os_unfair_lock>
    private var cache: [CacheKey: CachedVerification] = [:]
    private var fullHashCount = 0

    init(
        trustedOwner: uid_t = 0,
        containerAppsRoot: String = defaultContainerAppsRoot,
    ) {
        self.trustedOwner = trustedOwner
        self.containerAppsRoot = containerAppsRoot
        cacheLock = .allocate(capacity: 1)
        cacheLock.initialize(to: os_unfair_lock())
    }

    deinit {
        cacheLock.deinitialize(count: 1)
        cacheLock.deallocate()
    }

    /// Number of full streaming SHA-256 verification passes that succeeded without a cache hit.
    var fullHashVerificationCount: Int {
        withCacheLock { fullHashCount }
    }

    /// Extracts `<canonicalRoot>/<UUID>/iGhostVT.app` iff `clientPath` strictly matches
    /// `<containerAppsRoot>/<UUID>/iGhostVT.app/iGhostVT` with a valid 36-char RFC 4122 UUID.
    func containerBundlePath(forExecutablePath clientPath: String) -> String? {
        guard Self.hasCleanAbsolutePath(clientPath),
              clientPath.hasSuffix(Self.appExecutableSuffix)
        else { return nil }

        let rawRoot = Self.trimTrailingSlashes(containerAppsRoot)
        guard let resolvedRoot = RuntimeEnvironment.canonicalPath(rawRoot),
              let canonicalClientPath = RuntimeEnvironment.canonicalPath(clientPath)
        else { return nil }
        let canonicalRoot = Self.trimTrailingSlashes(resolvedRoot)

        guard let uuidComponent = Self.extractUUIDComponent(from: canonicalClientPath, under: canonicalRoot),
              Self.isValidUUID(uuidComponent),
              clientPath.hasSuffix("/\(uuidComponent)\(Self.appExecutableSuffix)")
        else { return nil }

        let uuidDirectory = Self.joinPath(canonicalRoot, uuidComponent)
        var uuidDirStat = stat()
        guard lstat(uuidDirectory, &uuidDirStat) == 0,
              uuidDirStat.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        else { return nil }

        let expectedBundle = "\(uuidDirectory)/\(Self.appBundleName)"
        let expectedExecutable = "\(expectedBundle)/\(Self.appExecutableName)"
        guard RuntimeEnvironment.canonicalPath(expectedBundle) == expectedBundle,
              canonicalClientPath == expectedExecutable
        else { return nil }

        return expectedBundle
    }

    /// Verifies that `clientPath` is a valid container mirror of `installedExecutablePath`.
    func verifyContainerClient(clientPath: String, installedExecutablePath: String) -> Bool {
        guard installedExecutablePath.hasSuffix(Self.appExecutableSuffix),
              DevicePeerPolicy.isOwnedExecutable(installedExecutablePath, owner: trustedOwner)
        else { return false }

        let installedBundleRaw = String(installedExecutablePath.dropLast(Self.appExecutableName.count + 1))
        guard let installedBundle = RuntimeEnvironment.canonicalPath(installedBundleRaw),
              RuntimeEnvironment.canonicalPath(installedExecutablePath) == "\(installedBundle)/\(Self.appExecutableName)",
              let containerBundle = containerBundlePath(forExecutablePath: clientPath)
        else { return false }

        return verifyMirror(installedBundlePath: installedBundle, containerBundlePath: containerBundle)
    }

    /// Verifies that `containerBundlePath` is an exact, trusted-owner whole-bundle mirror of `installedBundlePath`.
    func verifyMirror(installedBundlePath: String, containerBundlePath: String) -> Bool {
        let key = CacheKey(
            installedBundlePath: installedBundlePath,
            containerBundlePath: containerBundlePath,
        )

        guard let installedSnapshot = scanTree(rootPath: installedBundlePath),
              let containerSnapshot = scanTree(rootPath: containerBundlePath),
              Self.snapshotsStructurallyMatch(installedSnapshot, containerSnapshot)
        else {
            invalidateCache(for: key)
            return false
        }

        let candidate = CachedVerification(installed: installedSnapshot, container: containerSnapshot)
        if withCacheLock({ cache[key] == candidate }) {
            return true
        }

        for index in 0 ..< installedSnapshot.count {
            let installedEntry = installedSnapshot[index]
            guard installedEntry.kind == .regularFile else { continue }
            let containerEntry = containerSnapshot[index]
            let installedPath = "\(installedBundlePath)/\(installedEntry.relativePath)"
            let containerPath = "\(containerBundlePath)/\(containerEntry.relativePath)"
            guard let installedDigest = Self.sha256OfRegularFile(
                at: installedPath,
                expected: installedEntry,
                trustedOwner: trustedOwner,
            ),
                let containerDigest = Self.sha256OfRegularFile(
                    at: containerPath,
                    expected: containerEntry,
                    trustedOwner: trustedOwner,
                ),
                installedDigest == containerDigest
            else {
                invalidateCache(for: key)
                return false
            }
        }

        withCacheLock {
            if cache[key] == nil, cache.count >= Self.maximumCacheEntries {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = candidate
            fullHashCount += 1
        }
        return true
    }

    // MARK: - Path & Symlink Validation

    static func isValidUUID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 36 else { return false }
        for (index, byte) in bytes.enumerated() {
            if index == 8 || index == 13 || index == 18 || index == 23 {
                guard byte == UInt8(ascii: "-") else { return false }
            } else {
                guard isASCIIHexDigit(byte) else { return false }
            }
        }
        return true
    }

    static func isSafeBundleSymlinkTarget(_ target: String, at relativePath: String) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/") else { return false }
        let pathComponents = relativePath.split(separator: "/")
        guard !pathComponents.isEmpty else { return false }
        var depth = pathComponents.count - 1
        for component in target.split(separator: "/", omittingEmptySubsequences: false) {
            switch component {
            case "", ".":
                continue
            case "..":
                depth -= 1
                if depth < 0 { return false }
            default:
                depth += 1
            }
        }
        return true
    }

    private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
            || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f"))
            || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "F"))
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

    private static func extractUUIDComponent(from clientPath: String, under root: String) -> String? {
        let prefix = root == "/" ? "/" : "\(root)/"
        guard clientPath.hasPrefix(prefix), clientPath.hasSuffix(appExecutableSuffix) else {
            return nil
        }
        let start = clientPath.index(clientPath.startIndex, offsetBy: prefix.count)
        let end = clientPath.index(clientPath.endIndex, offsetBy: -appExecutableSuffix.count)
        guard start < end else { return nil }
        return String(clientPath[start ..< end])
    }

    // MARK: - Tree Scanning & Hashing

    private func scanTree(rootPath: String) -> [EntryMetadata]? {
        var rootStat = stat()
        guard lstat(rootPath, &rootStat) == 0,
              rootStat.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              Self.isTrustedMetadata(rootStat, trustedOwner: trustedOwner)
        else { return nil }

        var entries: [EntryMetadata] = [
            EntryMetadata(relativePath: "", kind: .directory, statInfo: rootStat, symlinkTarget: nil),
        ]
        guard walkDirectory(
            fullPath: rootPath,
            relativePrefix: "",
            expectedStat: rootStat,
            depth: 0,
            entries: &entries,
        ) else { return nil }

        entries.sort { $0.relativePath < $1.relativePath }
        return entries
    }

    private func walkDirectory(
        fullPath: String,
        relativePrefix: String,
        expectedStat: stat,
        depth: Int,
        entries: inout [EntryMetadata],
    ) -> Bool {
        guard depth < Self.maximumTreeDepth else { return false }

        var subdirectories: [(fullPath: String, relativePath: String, statInfo: stat)] = []
        do {
            let fd = open(fullPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return false }

            var fdStat = stat()
            guard fstat(fd, &fdStat) == 0,
                  fdStat.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                  fdStat.st_dev == expectedStat.st_dev,
                  fdStat.st_ino == expectedStat.st_ino,
                  Self.isTrustedMetadata(fdStat, trustedOwner: trustedOwner)
            else {
                close(fd)
                return false
            }

            guard let dir = fdopendir(fd) else {
                close(fd)
                return false
            }
            defer { closedir(dir) }

            while true {
                errno = 0
                guard let entry = readdir(dir) else {
                    guard errno == 0 else { return false }
                    break
                }
                guard let name = Self.entryName(from: entry.pointee) else {
                    return false
                }
                if name == "." || name == ".." {
                    continue
                }
                guard entries.count < Self.maximumTreeEntries else {
                    return false
                }

                let childRelative = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
                let childFull = "\(fullPath)/\(name)"
                var childStat = stat()
                guard lstat(childFull, &childStat) == 0,
                      Self.isTrustedMetadata(childStat, trustedOwner: trustedOwner)
                else { return false }

                switch childStat.st_mode & mode_t(S_IFMT) {
                case mode_t(S_IFDIR):
                    entries.append(EntryMetadata(
                        relativePath: childRelative,
                        kind: .directory,
                        statInfo: childStat,
                        symlinkTarget: nil,
                    ))
                    subdirectories.append((childFull, childRelative, childStat))
                case mode_t(S_IFREG):
                    entries.append(EntryMetadata(
                        relativePath: childRelative,
                        kind: .regularFile,
                        statInfo: childStat,
                        symlinkTarget: nil,
                    ))
                case mode_t(S_IFLNK):
                    guard let target = Self.readSymlinkTarget(at: childFull),
                          Self.isSafeBundleSymlinkTarget(target, at: childRelative)
                    else { return false }
                    entries.append(EntryMetadata(
                        relativePath: childRelative,
                        kind: .symlink,
                        statInfo: childStat,
                        symlinkTarget: target,
                    ))
                default:
                    return false
                }
            }
        }

        for child in subdirectories {
            guard walkDirectory(
                fullPath: child.fullPath,
                relativePrefix: child.relativePath,
                expectedStat: child.statInfo,
                depth: depth + 1,
                entries: &entries,
            ) else { return false }
        }
        return true
    }

    private static func isTrustedMetadata(_ info: stat, trustedOwner: uid_t) -> Bool {
        info.st_uid == trustedOwner && info.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0
    }

    private static func snapshotsStructurallyMatch(_ lhs: [EntryMetadata], _ rhs: [EntryMetadata]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for index in 0 ..< lhs.count {
            let a = lhs[index]
            let b = rhs[index]
            guard a.relativePath == b.relativePath, a.kind == b.kind else { return false }
            switch a.kind {
            case .directory:
                break
            case .regularFile:
                guard a.size == b.size else { return false }
            case .symlink:
                guard a.symlinkTarget != nil, a.symlinkTarget == b.symlinkTarget else { return false }
            }
        }
        return true
    }

    private static func entryName(from entry: dirent) -> String? {
        let nameLength = Int(entry.d_namlen)
        return withUnsafeBytes(of: entry.d_name) { raw in
            guard nameLength > 0, nameLength < raw.count else { return nil }
            let slice = raw[0 ..< nameLength]
            let name = String(decoding: slice, as: UTF8.self)
            guard name.utf8.elementsEqual(slice) else { return nil }
            return name
        }
    }

    private static func readSymlinkTarget(at path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
        let length = buffer.withUnsafeMutableBufferPointer { ptr -> Int in
            guard let base = ptr.baseAddress else { return -1 }
            return readlink(path, base, ptr.count - 1)
        }
        guard length > 0, length < buffer.count - 1 else { return nil }
        let bytes = buffer[0 ..< length].map { UInt8(bitPattern: $0) }
        let target = String(decoding: bytes, as: UTF8.self)
        guard target.utf8.elementsEqual(bytes) else { return nil }
        return target
    }

    private static func sha256OfRegularFile(
        at path: String,
        expected: EntryMetadata,
        trustedOwner: uid_t,
    ) -> [UInt8]? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              isTrustedMetadata(info, trustedOwner: trustedOwner),
              info.st_dev == expected.dev,
              info.st_ino == expected.ino,
              info.st_size == expected.size,
              info.st_mtimespec.tv_sec == expected.mtimeSec,
              info.st_mtimespec.tv_nsec == expected.mtimeNsec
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
            guard totalRead <= expected.size else { return nil }
            buffer.withUnsafeBytes { raw in
                _ = CC_SHA256_Update(&context, raw.baseAddress, CC_LONG(count))
            }
        }
        guard totalRead == expected.size else { return nil }

        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        digest.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            _ = CC_SHA256_Final(base, &context)
        }
        return digest
    }

    // MARK: - Cache Helpers

    private func invalidateCache(for key: CacheKey) {
        withCacheLock {
            _ = cache.removeValue(forKey: key)
        }
    }

    private func withCacheLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(cacheLock)
        defer { os_unfair_lock_unlock(cacheLock) }
        return body()
    }
}
