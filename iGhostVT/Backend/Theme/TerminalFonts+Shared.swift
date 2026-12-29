//
//  TerminalFonts+Shared.swift
//  iGhostVT
//

import Foundation

extension TerminalFonts {
    #if os(iOS) && !targetEnvironment(macCatalyst)
        /// Besides those opened in the app, the ones that came with a package of the bootstrap.
        static let shared = TerminalFonts(
            own: PackageArchitecture.sharedFolder.appendingPathComponent("Fonts", isDirectory: true),
            managed: PackageArchitecture.installRoot.map {
                URL(fileURLWithPath: $0 + "/usr/share/ighostvt/fonts", isDirectory: true)
            }
        )
    #else
        /// Only those opened in the app.
        static let shared = TerminalFonts(
            own: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("iGhostVT/Fonts", isDirectory: true),
            managed: nil
        )
    #endif
}
