//
//  TerminalContractStubs.swift
//  iGhostVT
//

import AppKit
import GhosttyTerminal

// The least that lets everything calling these compile. mac-shell replaces this file with the real ones.

final class LockableTerminalView: AppTerminalView {
    var isInteractionLocked = false
    var isSoftwareKeyboardLocked = false
    var uploadDroppedFiles: (@MainActor ([URL]) async -> [String?])?
    var onDroppedPaths: (@MainActor ([String]) -> Void)?
    var awaitConnection: (@MainActor () async -> Bool)?
    var terminalColumns: (@MainActor () -> Int?)?
    var onFind: (@MainActor (String?) -> Void)?
    var onLockedTouch: (() -> Void)?

    func picture() -> PlatformImage? {
        nil
    }
}
