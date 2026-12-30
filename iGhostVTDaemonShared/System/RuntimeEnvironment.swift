import Darwin

/// Detects the active bootstrap layout (roothide, rootless, or none) from this binary's path
/// and converts between bootstrap vocabulary (`bootstrapPath`/`systemPath`) and kernel paths (`resolve`).
enum RuntimeEnvironment {
    private static let installDirectory = "/usr/libexec"
    private static let rootlessPrefix = "/var/jb"

    enum Bootstrap: Equatable {
        case none
        /// `prefix` is compiled into binaries (`/var/jb`); `root` is its canonical target for kernel path matching.
        case rootless(prefix: String, root: String)
        /// vroot-linked programs treat `jbroot` as `/` and reach the untouched OS under `/rootfs`.
        case roothide(jbroot: String)

        func bootstrapPath(_ path: String) -> String {
            switch self {
            case .none, .roothide:
                path
            case let .rootless(prefix, _):
                path == prefix || path.hasPrefix(prefix + "/") ? path : prefix + path
            }
        }

        func systemPath(_ path: String) -> String {
            switch self {
            case .none, .rootless: path
            case .roothide: "/rootfs" + path
            }
        }

        /// Converts a bootstrap-vocabulary path to a kernel syscall path (roothide `jbroot()`, no-op elsewhere).
        func resolve(_ path: String) -> String {
            switch self {
            case .none, .rootless: path
            case let .roothide(jbroot): path.hasPrefix("/") ? jbroot + path : path
            }
        }

        var root: String? {
            switch self {
            case .none: nil
            case let .rootless(_, root): root
            case let .roothide(jbroot): jbroot
            }
        }

        func isExecutable(_ bootstrapPath: String) -> Bool {
            var metadata = stat()
            let resolved = resolve(bootstrapPath)
            guard stat(resolved, &metadata) == 0 else { return false }
            return metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
                && access(resolved, X_OK) == 0
        }

        static let marker = "@jb"
    }

    static let bootstrap: Bootstrap = detect()

    static func bootstrapPath(_ path: String) -> String {
        bootstrap.bootstrapPath(path)
    }

    static func systemPath(_ path: String) -> String {
        bootstrap.systemPath(path)
    }

    static func resolve(_ path: String) -> String {
        bootstrap.resolve(path)
    }

    /// Rewrites a kernel path inside the bootstrap against `@jb` for display (never handed back to syscalls).
    static func displaySpelling(of kernelPath: String) -> String? {
        guard let root = bootstrap.root else { return nil }
        return spelling(of: kernelPath, under: root, as: Bootstrap.marker)
    }

    /// Rewrites `path` under `root` as `marker`, canonicalizing both sides so `/var` and `/private/var` match.
    static func spelling(of path: String, under root: String, as marker: String) -> String? {
        let path = canonicalPath(path) ?? path
        var root = canonicalPath(root) ?? root
        while root.hasSuffix("/") {
            root.removeLast()
        }
        guard path.hasPrefix(root) else { return nil }
        let rest = path.dropFirst(root.count)
        if rest.isEmpty {
            return marker
        }
        guard rest.hasPrefix("/") else { return nil }
        return marker + rest
    }

    static func isExecutable(_ bootstrapPath: String) -> Bool {
        bootstrap.isExecutable(bootstrapPath)
    }

    private static func detect() -> Bootstrap {
        guard let executable = currentExecutablePath(),
              let slash = executable.lastIndex(of: "/")
        else { return .none }
        let directory = String(executable[..<slash])
        guard directory.hasSuffix(installDirectory) else { return .none }
        let root = String(directory.dropLast(installDirectory.count))
        guard !root.isEmpty else { return .none }
        // `/var/jb` may be a symlink; compare canonical roots while preserving the literal prefix.
        if canonicalPath(rootlessPrefix) == root {
            return .rootless(prefix: rootlessPrefix, root: root)
        }
        return .roothide(jbroot: root)
    }

    static func currentExecutablePath() -> String? {
        executablePath(pid: getpid())
    }

    /// Path to an executable installed beside the current process binary.
    static func siblingPath(_ name: String) -> String? {
        guard let own = currentExecutablePath(), let slash = own.lastIndex(of: "/") else { return nil }
        return String(own[...slash]) + name
    }

    static func executablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let result = buffer.withUnsafeMutableBytes {
            ighostvtProcPIDPath(pid, $0.baseAddress!, UInt32($0.count))
        }
        guard result > 0 else { return nil }
        return canonicalPath(String(cString: buffer))
    }

    static func canonicalPath(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let result = path.withCString { source in
            buffer.withUnsafeMutableBufferPointer { realpath(source, $0.baseAddress) }
        }
        return result.map { _ in String(cString: buffer) }
    }
}
