import Darwin
import Foundation

/// Resolves what a session executes: `execve` paths use `RuntimeEnvironment.resolve`,
/// while environment paths stay in bootstrap vocabulary (`bootstrapPath`/`systemPath`).
enum ShellLaunch {
    struct Plan {
        var command: [String]
        var environment: [String: String]
        var credentials: Credentials?
        var workingDirectory: String?

        init(
            command: [String],
            environment: [String: String],
            credentials: Credentials? = nil,
            workingDirectory: String? = nil,
        ) {
            self.command = command
            self.environment = environment
            self.credentials = credentials
            self.workingDirectory = workingDirectory
        }
    }

    struct Credentials: Equatable {
        var uid: uid_t
        var gid: gid_t
    }

    private static let fallbackShells = [
        "/bin/zsh",
        "/bin/bash",
        "/bin/sh",
    ]

    static var availableShellPaths: [String] {
        [
            "/usr/bin/fish",
            "/bin/zsh",
            "/bin/bash",
            "/bin/sh",
        ].filter { locate($0) != nil }
    }

    private static let bootstrapBinaryDirectories = [
        "/usr/local/sbin",
        "/usr/local/bin",
        "/usr/sbin",
        "/usr/bin",
        "/sbin",
        "/bin",
    ]

    private static var fallbackPath: String {
        var directories: [String] = []
        let candidates = bootstrapBinaryDirectories.map(RuntimeEnvironment.bootstrapPath)
            + bootstrapBinaryDirectories.dropFirst(2).map(RuntimeEnvironment.systemPath)
        for directory in candidates where !directories.contains(directory) {
            directories.append(directory)
        }
        return directories.joined(separator: ":")
    }

    /// Checked at the real root (`/usr/share/locale`), where iOS ships only `UTF-8/LC_CTYPE`.
    private static let localeCandidates = [
        "en_US.UTF-8",
        "UTF-8",
    ]

    /// Export via `LC_CTYPE` alone (never `LANG`/`LC_ALL`): iOS's `UTF-8` locale has only `LC_CTYPE`,
    /// so `LANG`/`LC_ALL` fails `setlocale` and falls back to C.
    static var preferredLocale: String {
        localeCandidates.first {
            FileManager.default.fileExists(atPath: "/usr/share/locale/\($0)/LC_CTYPE")
        } ?? "UTF-8"
    }

    private static let preferredUserName = "mobile"
    private static let preferredUserID: uid_t = 501

    /// Sessions run as `mobile` (501) on device rather than root; off-device degrades to current user.
    private static var sessionUser: PasswdEntry? {
        PasswdEntry.forUser(name: preferredUserName)
            ?? PasswdEntry.forUser(id: preferredUserID)
            ?? PasswdEntry.forCurrentUser()
    }

    static func credentials(for user: PasswdEntry?) -> Credentials? {
        guard let user, getuid() == 0, user.uid != 0 else { return nil }
        return Credentials(uid: user.uid, gid: user.gid)
    }

    static var sessionCredentials: Credentials? {
        credentials(for: sessionUser)
    }

    private static func baseEnvironment(for user: PasswdEntry?) -> [String: String] {
        var environment = [
            "TERM": "xterm-256color",
            "COLORTERM": "truecolor",
            "TERM_PROGRAM": "iGhostVT",
            "LC_TERMINAL": "iGhostVT",
            "LC_CTYPE": preferredLocale,
        ]
        environment.merge(userEnvironment(for: user)) { current, _ in current }
        environment["PATH"] = fallbackPath
        return environment
    }

    /// Spawns the shell directly instead of Procursus `login`: `pam_launchd.so` moves `login` sessions
    /// into a bootstrap namespace that cannot reach `com.apple.dnssd.service` (breaking DNS).
    static func plan(requestedShell: String?) -> Plan? {
        let user = sessionUser
        return shell(requested: requestedShell, login: user?.shell).map { directShellPlan(shell: $0, user: user) }
    }

    /// An iPhone or iPad whose login shell was never set has `sh`, which shows the bootstrap's bash prompt as its bare
    /// codes, `\h:\w \u$`. The Mac's own `sh` has a prompt it can read.
    private static let passesOverSh: Bool = {
        #if os(macOS) || targetEnvironment(macCatalyst)
            false
        #else
            true
        #endif
    }()

    /// The one place that decides which shell starts. One that is asked for starts or nothing does. Without one it is
    /// the login shell, or zsh, bash and `sh` in turn when there is none; `passesOverSh` prefers the first two to a login
    /// shell that is a plain `sh`.
    static func shell(
        requested: String?,
        login: String?,
        passesOverSh: Bool = passesOverSh,
        isExecutable: (String) -> Bool = RuntimeEnvironment.isExecutable,
    ) -> String? {
        if let requested, !requested.isEmpty {
            guard requested.hasPrefix("/") else { return nil }
            return [requested, RuntimeEnvironment.bootstrapPath(requested)].first(where: isExecutable)
        }
        let login = login.flatMap { isExecutable($0) ? $0 : nil }
        if let login, !(passesOverSh && isPlainSh(login)) {
            return login
        }
        let others = fallbackShells.map(RuntimeEnvironment.bootstrapPath).filter(isExecutable)
        return others.first { !isPlainSh($0) } ?? login ?? others.first
    }

    private static func isPlainSh(_ path: String) -> Bool {
        ["sh", "dash"].contains(URL(fileURLWithPath: path).lastPathComponent)
    }

    /// What starts when no shell is asked for, as the app spells it, without the bootstrap's prefix: the one of
    /// `availableShellPaths` where it is among them, `/bin/zsh` for `/var/jb/usr/bin/zsh`.
    static var automaticShellPath: String? {
        guard let shell = shell(requested: nil, login: sessionUser?.shell) else { return nil }
        let prefix = RuntimeEnvironment.bootstrapPath("")
        return availableShellPaths.first { locate($0).map { isSameShell($0, shell) } == true }
            ?? (shell.hasPrefix(prefix + "/") ? String(shell.dropFirst(prefix.count)) : shell)
    }

    /// By name too: `sh` can be a link to bash, and is another shell under that name.
    private static func isSameShell(_ one: String, _ other: String) -> Bool {
        URL(fileURLWithPath: one).lastPathComponent == URL(fileURLWithPath: other).lastPathComponent
            && RuntimeEnvironment.canonicalPath(RuntimeEnvironment.resolve(one))
            == RuntimeEnvironment.canonicalPath(RuntimeEnvironment.resolve(other))
    }

    private static func directShellPlan(shell: String, user: PasswdEntry?) -> Plan {
        var environment = baseEnvironment(for: user)
        environment["SHELL"] = shell
        // Must run after `HOME` is set so bash integration places `HISTFILE` correctly.
        let integrationArguments = ShellIntegration.apply(shell: shell, to: &environment)
        return Plan(
            command: [RuntimeEnvironment.resolve(shell)] + integrationArguments + ["-il"],
            environment: environment,
            credentials: credentials(for: user),
            workingDirectory: workingDirectory(for: user),
        )
    }

    static func workingDirectory(for user: PasswdEntry?) -> String? {
        guard let user, !user.home.isEmpty else { return nil }
        return [RuntimeEnvironment.resolve(user.home), user.home].first(where: isDirectory)
    }

    /// Resolved once for `~` display formatting (roothide's home is `<jbroot>/var/mobile`).
    static let sessionHomeDirectory: String? = workingDirectory(for: sessionUser)

    private static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    static func verbatimPlan(command: [String]) -> Plan {
        let user = sessionUser
        var environment = baseEnvironment(for: user)
        if let shell = shell(requested: nil, login: user?.shell) {
            environment["SHELL"] = shell
        }
        return Plan(
            command: command,
            environment: environment,
            credentials: credentials(for: user),
            workingDirectory: workingDirectory(for: user),
        )
    }

    private static func userEnvironment(for user: PasswdEntry?) -> [String: String] {
        guard let user else { return [:] }
        return [
            "HOME": user.home,
            "USER": user.name,
            "LOGNAME": user.name,
        ]
    }

    static func validate(_ command: [String]) -> [String]? {
        guard command.count <= iGhostVTProtocol.maximumCommandArgumentCount,
              let executable = command.first,
              executable.hasPrefix("/"),
              RuntimeEnvironment.isExecutable(executable)
        else { return nil }
        var resolved = command
        resolved[0] = RuntimeEnvironment.resolve(executable)
        return resolved
    }

    private static func locate(_ shell: String) -> String? {
        [shell, RuntimeEnvironment.bootstrapPath(shell)].first(where: RuntimeEnvironment.isExecutable)
    }
}

/// Reads the bootstrap's `/etc/passwd` directly (`getpwuid` queries the untouched system database).
struct PasswdEntry {
    var name: String
    var uid: uid_t
    var gid: gid_t
    var home: String
    var shell: String

    static func forCurrentUser() -> PasswdEntry? {
        forUser(id: getuid()) ?? systemEntry(id: getuid())
    }

    static func forUser(id: uid_t) -> PasswdEntry? {
        first { $0.uid == id }
    }

    static func forUser(name: String) -> PasswdEntry? {
        first { $0.name == name }
    }

    private static func first(where matches: (PasswdEntry) -> Bool) -> PasswdEntry? {
        guard let contents = try? String(
            contentsOfFile: RuntimeEnvironment.resolve(RuntimeEnvironment.bootstrapPath("/etc/passwd")),
            encoding: .utf8,
        ) else { return nil }

        for line in contents.split(separator: "\n") {
            guard !line.hasPrefix("#") else { continue }
            let fields = line.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count >= 7,
                  let uid = uid_t(fields[2]),
                  let gid = gid_t(fields[3])
            else { continue }
            let entry = PasswdEntry(
                name: String(fields[0]),
                uid: uid,
                gid: gid,
                home: String(fields[5]),
                shell: String(fields[6]),
            )
            if matches(entry) {
                return entry
            }
        }
        return nil
    }

    private static func systemEntry(id: uid_t) -> PasswdEntry? {
        guard let pwd = getpwuid(id) else { return nil }
        return PasswdEntry(
            name: String(cString: pwd.pointee.pw_name),
            uid: pwd.pointee.pw_uid,
            gid: pwd.pointee.pw_gid,
            home: String(cString: pwd.pointee.pw_dir),
            shell: String(cString: pwd.pointee.pw_shell),
        )
    }
}
