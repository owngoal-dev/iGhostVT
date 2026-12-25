//
//  EditionText+Welcome.swift
//  iGhostVT
//

import Foundation

/// What iGhostVT says of itself in the welcome. Ghost Remote's is in `GhostRemote/EditionText.swift`.
extension EditionText {
    /// Ends in the name, where a language allows it, and has it on a line of its own.
    static var welcome: String {
        String(localized: "Welcome to iGhostVT")
    }

    static var welcomeSubtitle: String {
        String(localized: "A real terminal for iPhone and iPad.")
    }

    static var welcomeFeatures: [WelcomeItem] {
        [
            WelcomeItem(
                symbol: "terminal",
                title: String(localized: "Ghostty's Engine"),
                detail: String(localized: "Drawn on the GPU, with Ghostty's catalog of themes.")
            ),
            WelcomeItem(
                symbol: "rectangle.stack",
                title: String(localized: "Sessions That Stay"),
                detail: String(localized: "Programs keep running after you quit the app, and their tabs reopen next time.")
            ),
            WelcomeItem(
                symbol: "keyboard",
                title: String(localized: "Accessory Keys"),
                detail: String(localized: "Esc, Ctrl and the arrows sit above the keyboard. Add your own in Settings.")
            ),
            WelcomeItem(
                symbol: "laptopcomputer.and.iphone",
                title: String(localized: "Remote Access"),
                detail: String(localized: "Open terminals on the devices you pair, encrypted end to end.")
            ),
        ]
    }

    static var welcomeNotices: [WelcomeItem] {
        [
            WelcomeItem(
                symbol: "chevron.left.forwardslash.chevron.right",
                title: String(localized: "Open Source"),
                detail: String(localized: "iGhostVT is open source under the MIT License.")
            ),
            WelcomeItem(
                symbol: "shield.slash",
                title: String(localized: "No Warranty"),
                detail: String(localized: """
                iGhostVT is provided as is, without warranty of any kind. To the extent the law allows, its authors are \
                not liable for loss of data or any other damage.
                """)
            ),
            WelcomeItem(
                symbol: "exclamationmark.triangle",
                title: String(localized: "Back Up First"),
                detail: String(localized: """
                Commands can change or delete data, and a wrong one can keep this device from starting.
                """)
            ),
        ]
    }
}
