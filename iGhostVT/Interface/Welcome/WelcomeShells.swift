//
//  WelcomeShells.swift
//  iGhostVT
//

import Foundation

/// The shells of this device, asked for as the welcome comes up and chosen from on its second page.
@MainActor
final class WelcomeShells {
    enum Answer {
        case shells(ShellChoices)
        /// The helper did not answer, or found no shell.
        case unknown
    }

    private static let settingKey = "Shell.path"

    /// Nil while the helper has yet to answer.
    private(set) var answer: Answer?
    var onAnswer: () -> Void = {}
    /// Nil leaves the setting as it is.
    var selection: String?

    func ask() {
        #if DEBUG
            if let (delay, shells) = Self.stagedAnswer() {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.take(shells) }
                return
            }
        #endif
        XPCDaemonTransport.listShells { shells in
            Task { @MainActor in self.take(shells) }
        }
    }

    private func take(_ shells: XPCDaemonTransport.ShellList?) {
        let choices = shells.flatMap {
            ShellChoices(available: $0.paths, automatic: $0.automatic, setting: Self.setting)
        }
        answer = choices.map(Answer.shells) ?? .unknown
        selection = choices?.suggested
        onAnswer()
    }

    func save() {
        guard case let .shells(choices) = answer, let selection else { return }
        let setting = choices.setting(for: selection)
        if setting != Self.setting {
            UserDefaults.standard.set(setting, forKey: Self.settingKey)
        }
    }

    private static var setting: String {
        UserDefaults.standard.string(forKey: settingKey) ?? ""
    }

    #if DEBUG
        /// A simulator has no helper. `-UITestShells /bin/zsh,/bin/sh` answers for one, `-UITestShells none` as one that
        /// is not there, `-UITestAutomaticShell` and `-UITestShellDelay` as told.
        private static func stagedAnswer() -> (delay: TimeInterval, shells: XPCDaemonTransport.ShellList?)? {
            let defaults = UserDefaults.standard
            guard let list = defaults.string(forKey: "UITestShells") else { return nil }
            let shells = list == "none" ? nil : XPCDaemonTransport.ShellList(
                paths: list.split(separator: ",").map(String.init),
                automatic: defaults.string(forKey: "UITestAutomaticShell")
            )
            return (defaults.double(forKey: "UITestShellDelay"), shells)
        }
    #endif
}
