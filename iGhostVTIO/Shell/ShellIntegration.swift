import Foundation

/// Injects libghostty-spm's MIT shell integration scripts under `/usr/share/ighostvt` (never GPLv3 upstream scripts).
/// Env vars use bootstrap vocabulary (`bootstrapPath`); existence checks use `resolve`.
enum ShellIntegration {
    private static var resourcesDirectory: String {
        RuntimeEnvironment.bootstrapPath("/usr/share/ighostvt")
    }

    private static let features = "title"

    /// Updates `environment` for `shell` and returns extra shell arguments (e.g. `--posix` for bash).
    static func apply(shell: String, to environment: inout [String: String]) -> [String] {
        let resources = resourcesDirectory
        guard directoryExists(resources + "/shell-integration") else { return [] }

        switch shellName(shell) {
        case "zsh":
            let directory = resources + "/shell-integration/zsh"
            guard directoryExists(directory) else { return [] }
            if let existing = environment["ZDOTDIR"] {
                environment["GHOSTTY_ZSH_ZDOTDIR"] = existing
            }
            environment["ZDOTDIR"] = directory

        case "bash":
            // Bash only reads `$ENV` in POSIX mode; the script exits POSIX mode and restores history.
            let script = resources + "/shell-integration/bash/ghostty.bash"
            guard fileExists(script) else { return [] }
            if let existing = environment["ENV"] {
                environment["GHOSTTY_BASH_ENV"] = existing
            }
            environment["ENV"] = script
            environment["GHOSTTY_BASH_INJECT"] = "1"
            if environment["HISTFILE"] == nil, let home = environment["HOME"] {
                environment["HISTFILE"] = home + "/.bash_history"
                environment["GHOSTTY_BASH_UNEXPORT_HISTFILE"] = "1"
            }
            environment["GHOSTTY_RESOURCES_DIR"] = resources
            environment["GHOSTTY_SHELL_FEATURES"] = features
            return ["--posix"]

        case "fish":
            let directory = resources + "/shell-integration"
            let existing = environment["XDG_DATA_DIRS"]
                ?? RuntimeEnvironment.bootstrapPath("/usr/local/share")
                + ":" + RuntimeEnvironment.bootstrapPath("/usr/share")
            environment["XDG_DATA_DIRS"] = directory + ":" + existing

        default:
            // `sh`/other shells have no integration and different startup rules.
            return []
        }

        environment["GHOSTTY_RESOURCES_DIR"] = resources
        environment["GHOSTTY_SHELL_FEATURES"] = features
        return []
    }

    private static func shellName(_ shell: String) -> String {
        URL(fileURLWithPath: shell).lastPathComponent
    }

    private static func directoryExists(_ bootstrapPath: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: RuntimeEnvironment.resolve(bootstrapPath),
            isDirectory: &isDirectory,
        )
        return exists && isDirectory.boolValue
    }

    private static func fileExists(_ bootstrapPath: String) -> Bool {
        FileManager.default.fileExists(atPath: RuntimeEnvironment.resolve(bootstrapPath))
    }
}
