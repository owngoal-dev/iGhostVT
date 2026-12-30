import Foundation

/// Which shell starts, on devices that have only the shells given.
func runShellRuleTests() {
    let sh = "/bin/sh", bash = "/bin/bash", zsh = "/bin/zsh", fish = "/usr/bin/fish"
    func shell(_ requested: String? = nil, login: String?, among shells: [String], onMac: Bool = false) -> String? {
        ShellLaunch.shell(requested: requested, login: login, passesOverSh: !onMac, isExecutable: shells.contains)
    }

    print("the shell that starts when none is asked for")
    check(shell(login: sh, among: [sh, bash, zsh, fish]) == zsh, "zsh in place of a login shell that is sh")
    check(shell(login: "/usr/bin/dash", among: ["/usr/bin/dash", sh, zsh]) == zsh, "or dash")
    check(shell(login: sh, among: [sh, bash]) == bash, "bash where there is no zsh")
    check(shell(login: sh, among: [sh]) == sh, "sh where there is neither")
    check(shell(login: sh, among: [sh, fish]) == sh, "fish only for who chose it")
    for login in [bash, zsh, fish, "/usr/local/bin/nu"] {
        check(shell(login: login, among: [sh, bash, zsh, login]) == login, "a login shell of \(login) stays")
    }
    check(shell(login: nil, among: [sh, bash, zsh]) == zsh, "zsh for a user without an entry")
    check(shell(login: nil, among: [sh]) == sh, "or sh, where that is all there is")
    check(shell(login: "/bin/gone", among: [sh, bash]) == bash, "and so with a login shell that is not installed")
    check(shell(login: nil, among: []) == nil, "none without any shell")

    print("the same on a Mac")
    check(shell(login: sh, among: [sh, bash, zsh], onMac: true) == sh, "a login shell of sh stays")
    check(shell(login: bash, among: [sh, bash, zsh], onMac: true) == bash, "as any other does")
    check(ShellLaunch.shell(requested: nil, login: sh) == sh, "and this helper goes by it")

    print("a shell that is asked for")
    check(shell(sh, login: zsh, among: [sh, bash, zsh]) == sh, "sh is sh, whatever the login shell")
    check(shell(sh, login: sh, among: [sh, bash, zsh]) == sh, "and with no other one in its place")
    check(shell("/bin/gone", login: zsh, among: [zsh]) == nil, "one that is not there is not replaced")
    check(shell("", login: bash, among: [bash, zsh]) == bash, "an empty name asks for none")

    let rootless = RuntimeEnvironment.Bootstrap.rootless(prefix: "/var/jb", root: "/private/var/jb")
    let jbroot = "/var/containers/Bundle/Application/.jbroot-0123456789ABCDEF"
    let roothide = RuntimeEnvironment.Bootstrap.roothide(jbroot: jbroot)

    print("rootless shell resolution")
    let rootlessShells = ["/var/jb/usr/bin/fish", "/var/jb/bin/zsh", "/var/jb/bin/bash", "/var/jb/bin/sh"]
    check(
        ShellLaunch.shell(
            requested: sh,
            login: "/var/jb/bin/zsh",
            passesOverSh: true,
            bootstrap: rootless,
            isExecutable: rootlessShells.contains,
        ) == "/var/jb/bin/sh",
        "an unprefixed requested shell resolves under /var/jb on rootless",
    )
    check(
        ShellLaunch.shell(
            requested: "/var/jb/bin/sh",
            login: "/var/jb/bin/zsh",
            passesOverSh: true,
            bootstrap: rootless,
            isExecutable: rootlessShells.contains,
        ) == "/var/jb/bin/sh",
        "an already-prefixed requested shell stays single-prefixed on rootless",
    )
    check(
        ShellLaunch.shell(
            requested: nil,
            login: fish,
            passesOverSh: true,
            bootstrap: rootless,
            isExecutable: rootlessShells.contains,
        ) == "/var/jb/usr/bin/fish",
        "an unprefixed login shell resolves under /var/jb on rootless",
    )
    check(
        ShellLaunch.shell(
            requested: nil,
            login: "/var/jb/usr/bin/fish",
            passesOverSh: true,
            bootstrap: rootless,
            isExecutable: rootlessShells.contains,
        ) == "/var/jb/usr/bin/fish",
        "an already-prefixed login shell stays as-is on rootless",
    )
    check(
        ShellLaunch.shell(
            requested: nil,
            login: sh,
            passesOverSh: true,
            bootstrap: rootless,
            isExecutable: ["/var/jb/bin/sh", "/var/jb/bin/zsh"].contains,
        ) == "/var/jb/bin/zsh",
        "an unprefixed sh login shell still yields to zsh on rootless iOS",
    )
    check(
        ShellLaunch.shell(
            requested: nil,
            login: sh,
            passesOverSh: true,
            bootstrap: rootless,
            isExecutable: ["/var/jb/bin/sh"].contains,
        ) == "/var/jb/bin/sh",
        "an unprefixed sh login shell stays when only sh is installed on rootless",
    )
    check(
        ShellLaunch.shell(
            requested: nil,
            login: "bin/zsh",
            passesOverSh: true,
            bootstrap: rootless,
            isExecutable: ["bin/zsh", "/var/jb/bin/sh"].contains,
        ) == "/var/jb/bin/sh",
        "a relative login shell is ignored",
    )

    print("command validation across bootstraps")
    check(
        ShellLaunch.validate(
            ["/bin/sh", "-c", "echo hi"],
            bootstrap: rootless,
            isExecutable: ["/var/jb/bin/sh"].contains,
        ) == ["/var/jb/bin/sh", "-c", "echo hi"],
        "rootless resolves /bin/sh to /var/jb/bin/sh",
    )
    check(
        ShellLaunch.validate(
            ["/var/jb/bin/sh", "-c", "echo hi"],
            bootstrap: rootless,
            isExecutable: ["/var/jb/bin/sh"].contains,
        ) == ["/var/jb/bin/sh", "-c", "echo hi"],
        "rootless keeps an already-prefixed /var/jb/bin/sh",
    )
    var rootlessPrefixedProbes: [String] = []
    check(
        ShellLaunch.validate(
            ["/var/jb/bin/nope", "arg"],
            bootstrap: rootless,
            isExecutable: { path in
                rootlessPrefixedProbes.append(path)
                return false
            },
        ) == nil,
        "rootless rejects a missing already-prefixed executable",
    )
    check(
        rootlessPrefixedProbes == ["/var/jb/bin/nope"],
        "rootless never double-prefixes /var/jb when probing (probed \(rootlessPrefixedProbes))",
    )
    var rootlessUnprefixedProbes: [String] = []
    check(
        ShellLaunch.validate(
            ["/bin/nope", "arg"],
            bootstrap: rootless,
            isExecutable: { path in
                rootlessUnprefixedProbes.append(path)
                return false
            },
        ) == nil,
        "rootless rejects a missing unprefixed executable",
    )
    check(
        rootlessUnprefixedProbes == ["/bin/nope", "/var/jb/bin/nope"],
        "rootless probes unprefixed then /var/jb-prefixed (probed \(rootlessUnprefixedProbes))",
    )
    check(
        ShellLaunch.validate(
            ["bin/sh", "-c", "echo hi"],
            bootstrap: rootless,
            isExecutable: ["bin/sh", "/var/jb/bin/sh"].contains,
        ) == nil,
        "rootless rejects a relative command path",
    )
    check(
        ShellLaunch.validate(
            [],
            bootstrap: rootless,
            isExecutable: ["/var/jb/bin/sh"].contains,
        ) == nil,
        "rootless rejects an empty command",
    )
    check(
        ShellLaunch.validate(
            ["/bin/sh", "-c", "echo hi"],
            bootstrap: roothide,
            isExecutable: ["/bin/sh"].contains,
        ) == ["\(jbroot)/bin/sh", "-c", "echo hi"],
        "roothide resolves command[0] into jbroot",
    )
    check(
        ShellLaunch.validate(
            ["/bin/nope", "-c", "echo hi"],
            bootstrap: roothide,
            isExecutable: ["/bin/sh"].contains,
        ) == nil,
        "roothide rejects a missing executable",
    )
    check(
        ShellLaunch.validate(
            ["/bin/sh", "-c", "echo hi"],
            bootstrap: .none,
            isExecutable: ["/bin/sh"].contains,
        ) == ["/bin/sh", "-c", "echo hi"],
        "macOS/none keeps an existing absolute command as-is",
    )
    check(
        ShellLaunch.validate(
            ["/bin/nope", "-c", "echo hi"],
            bootstrap: .none,
            isExecutable: ["/bin/sh"].contains,
        ) == nil,
        "macOS/none rejects a missing executable",
    )
    check(
        ShellLaunch.validate(
            ["sh", "-c", "echo hi"],
            bootstrap: .none,
            isExecutable: ["sh", "/bin/sh"].contains,
        ) == nil,
        "macOS/none rejects a relative command path",
    )

    // Exercise default bootstrap.isExecutable against real files on disk.
    let tempBase = FileManager.default.temporaryDirectory
        .appendingPathComponent("ighostvt-shell-rules-\(getpid())-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tempBase) }
    do {
        let fakeRoot = tempBase.appendingPathComponent("root")
        let fakeBin = fakeRoot.appendingPathComponent("bin")
        let fakeEtc = fakeRoot.appendingPathComponent("etc")
        let fakeSystemEtc = tempBase.appendingPathComponent("sys-etc")
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeEtc, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeSystemEtc, withIntermediateDirectories: true)

        let fakeSh = fakeBin.appendingPathComponent("igvt-fake-sh")
        try Data("#!/bin/sh\n".utf8).write(to: fakeSh)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSh.path)

        let nonExec = fakeBin.appendingPathComponent("igvt-not-exec")
        try Data("plain".utf8).write(to: nonExec)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExec.path)

        let diskRootless = RuntimeEnvironment.Bootstrap.rootless(prefix: fakeRoot.path, root: fakeRoot.path)
        check(
            ShellLaunch.validate(["/bin/igvt-fake-sh", "-c", "ok"], bootstrap: diskRootless)
                == [fakeSh.path, "-c", "ok"],
            "real-filesystem rootless validate resolves unprefixed executable under bootstrap prefix",
        )
        check(
            ShellLaunch.validate([fakeSh.path, "-c", "ok"], bootstrap: diskRootless)
                == [fakeSh.path, "-c", "ok"],
            "real-filesystem rootless validate accepts already-prefixed executable",
        )
        check(
            ShellLaunch.validate(["/bin/igvt-not-exec"], bootstrap: diskRootless) == nil,
            "real-filesystem rootless validate rejects non-executable file",
        )
        check(
            ShellLaunch.validate(["/bin"], bootstrap: diskRootless) == nil,
            "real-filesystem rootless validate rejects directory",
        )

        let diskRoothide = RuntimeEnvironment.Bootstrap.roothide(jbroot: fakeRoot.path)
        check(
            ShellLaunch.validate(["/bin/igvt-fake-sh", "-c", "ok"], bootstrap: diskRoothide)
                == [fakeSh.path, "-c", "ok"],
            "real-filesystem roothide validate resolves executable inside jbroot",
        )
        check(
            ShellLaunch.validate(["/bin/igvt-not-exec"], bootstrap: diskRoothide) == nil,
            "real-filesystem roothide validate rejects non-executable file",
        )

        print("passwd fallback across bootstraps")
        check(
            PasswdEntry.passwdFilePaths(bootstrap: .none) == ["/etc/passwd"],
            "macOS/none reads only /etc/passwd",
        )
        check(
            PasswdEntry.passwdFilePaths(bootstrap: rootless) == ["/var/jb/etc/passwd", "/etc/passwd"],
            "rootless reads /var/jb/etc/passwd before falling back to /etc/passwd",
        )
        check(
            PasswdEntry.passwdFilePaths(bootstrap: roothide) == ["\(jbroot)/etc/passwd", "\(jbroot)/rootfs/etc/passwd"],
            "roothide reads jbroot /etc/passwd before falling back to /rootfs/etc/passwd",
        )

        let primaryPasswd = fakeEtc.appendingPathComponent("passwd")
        let fallbackPasswd = fakeSystemEtc.appendingPathComponent("passwd")
        try "mobile:*:501:501:Mobile:/var/mobile:/bin/sh\n".write(
            to: fallbackPasswd,
            atomically: true,
            encoding: .utf8,
        )

        let missingPrimary = PasswdEntry.forUser(name: "mobile", in: [primaryPasswd.path, fallbackPasswd.path])
        check(
            missingPrimary == PasswdEntry(name: "mobile", uid: 501, gid: 501, home: "/var/mobile", shell: "/bin/sh"),
            "missing bootstrap passwd falls back to system passwd by name",
        )
        check(
            PasswdEntry.forUser(id: 501, in: [primaryPasswd.path, fallbackPasswd.path]) == missingPrimary,
            "missing bootstrap passwd falls back to system passwd by uid",
        )

        try "root:*:0:0:Root:/var/root:/bin/sh\n".write(to: primaryPasswd, atomically: true, encoding: .utf8)
        check(
            PasswdEntry.forUser(name: "mobile", in: [primaryPasswd.path, fallbackPasswd.path]) == missingPrimary,
            "bootstrap passwd without mobile still falls back to system passwd",
        )

        try "mobile:*:501:501:Mobile:/var/mobile:/var/jb/bin/zsh\n".write(
            to: primaryPasswd,
            atomically: true,
            encoding: .utf8,
        )
        check(
            PasswdEntry.forUser(name: "mobile", in: [primaryPasswd.path, fallbackPasswd.path])?.shell
                == "/var/jb/bin/zsh",
            "bootstrap passwd entry takes precedence over system passwd",
        )
        try "custom:*:501:501:Custom:/var/mobile:/var/jb/usr/bin/fish\n".write(
            to: primaryPasswd,
            atomically: true,
            encoding: .utf8,
        )
        check(
            PasswdEntry.forUser(name: "mobile", id: 501, in: [primaryPasswd.path, fallbackPasswd.path])
                == PasswdEntry(name: "custom", uid: 501, gid: 501, home: "/var/mobile", shell: "/var/jb/usr/bin/fish"),
            "bootstrap uid 501 entry takes precedence over system mobile entry",
        )
        check(
            PasswdEntry.forUser(name: "ighostvt-no-such-user", in: [primaryPasswd.path, fallbackPasswd.path]) == nil,
            "unknown user returns nil across both passwd files",
        )
        check(
            PasswdEntry.systemEntry(name: "root")?.uid == 0
                && PasswdEntry.systemEntry(id: 0)?.name == "root"
                && PasswdEntry.forCurrentUser()?.uid == getuid(),
            "systemEntry and forCurrentUser look up users via libc",
        )
        check(
            PasswdEntry.systemEntry(name: "ighostvt-no-such-user-xyz") == nil,
            "systemEntry returns nil for an unknown user",
        )
    } catch {
        check(false, "creating temporary bootstrap test fixture succeeded (\(error))")
    }
}
