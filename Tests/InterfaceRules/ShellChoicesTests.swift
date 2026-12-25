import Foundation

func shellChoicesTests() {
    let all = ["/usr/bin/fish", "/bin/zsh", "/bin/bash", "/bin/sh"]
    func suggested(_ available: [String], automatic: String? = nil, setting: String = "") -> String? {
        ShellChoices(available: available, automatic: automatic, setting: setting)?.suggested
    }

    print("shell-choices: what is chosen to begin with")
    check(suggested(all, automatic: "/bin/zsh", setting: "/bin/bash"), "/bin/bash", "the one already set")
    check(suggested(all, automatic: "/bin/zsh", setting: "/bin/sh"), "/bin/sh", "even a basic one")
    check(suggested(all, automatic: "/bin/bash"), "/bin/bash", "else what Automatic starts")
    check(suggested(all, automatic: "/bin/sh"), "/bin/zsh", "unless that is a basic one")
    check(suggested(all), "/bin/zsh", "an older helper does not say: zsh first")
    check(suggested(["/usr/bin/fish", "/bin/bash", "/bin/sh"]), "/bin/bash", "then bash")
    check(suggested(["/usr/bin/fish", "/bin/sh"]), "/usr/bin/fish", "then fish")
    check(suggested(["/bin/sh"], automatic: "/bin/sh"), "/bin/sh", "and sh when there is nothing else")
    check(suggested([]), nil, "no shells, no choice")

    print("shell-choices: what is offered")
    func offered(automatic: String? = nil, setting: String = "") -> [String]? {
        ShellChoices(available: ["/bin/zsh", "/bin/sh"], automatic: automatic, setting: setting)?.paths
    }
    check(offered(automatic: "/bin/zsh"), ["/bin/zsh", "/bin/sh"], "what the helper lists")
    check(offered(setting: "/opt/nu"), ["/opt/nu", "/bin/zsh", "/bin/sh"], "with the one set by hand")
    check(offered(automatic: "/usr/bin/nu"), ["/usr/bin/nu", "/bin/zsh", "/bin/sh"], "or a login shell of another kind")
    check(offered(automatic: "/usr/bin/dash"), ["/bin/zsh", "/bin/sh"], "but no second basic one")

    print("shell-choices: what is stored")
    func stored(_ path: String, automatic: String?, setting: String = "") -> String? {
        ShellChoices(available: all, automatic: automatic, setting: setting)?.setting(for: path)
    }
    check(stored("/bin/zsh", automatic: "/bin/zsh"), "", "what Automatic starts leaves the setting on Automatic")
    check(stored("/bin/zsh", automatic: "/bin/sh"), "/bin/zsh", "another one is set")
    check(stored("/bin/zsh", automatic: nil), "/bin/zsh", "and so is any while the helper does not say what Automatic starts")
    check(stored("/bin/zsh", automatic: "/bin/zsh", setting: "/bin/bash"), "/bin/zsh", "a setting made before stays one")
}
