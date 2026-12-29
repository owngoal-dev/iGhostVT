//
//  FontRemoval.swift
//  iGhostVT
//

import Foundation

/// The question before a font that was opened in the app is removed in Settings.
@MainActor
enum FontRemoval {
    static func confirm(_ font: FontPackage, in window: PlatformWindow?) {
        SystemAlert(
            verbatim: String(localized: "Remove the Font “\(font.family)”?"),
            actions: [
                AlertAction("Cancel", role: .cancel),
                AlertAction("Remove", role: .destructive) {
                    do {
                        try TerminalFonts.shared.remove(font)
                    } catch {
                        AppLog.error(.ghostty, "could not remove the font \(font.identifier): \(error)")
                    }
                },
            ]
        )
        .present(in: window)
    }
}
