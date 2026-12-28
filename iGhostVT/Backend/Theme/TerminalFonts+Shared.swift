//
//  TerminalFonts+Shared.swift
//  iGhostVT
//

#if os(iOS) && !targetEnvironment(macCatalyst)
    import Foundation

    extension TerminalFonts {
        static let shared = TerminalFonts(
            own: PackageArchitecture.sharedFolder.appendingPathComponent("Fonts", isDirectory: true),
            managed: PackageArchitecture.installRoot.map {
                URL(fileURLWithPath: $0 + "/usr/share/ighostvt/fonts", isDirectory: true)
            }
        )
    }
#endif
