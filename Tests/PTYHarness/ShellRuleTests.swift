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
}
