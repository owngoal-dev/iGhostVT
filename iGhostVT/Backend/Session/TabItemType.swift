//
//  TabItemType.swift
//  iGhostVT
//

import UniformTypeIdentifiers

enum TabItemType {
    /// Process-private type conforming to nothing (declared in Info.plist) so `TerminalDropDelegate` ignores tab drags.
    static let type = UTType(exportedAs: "\(AppEdition.identifierPrefix).tab")
}
