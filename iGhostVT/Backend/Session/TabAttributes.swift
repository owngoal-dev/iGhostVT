//
//  TabAttributes.swift
//  iGhostVT
//

import Combine
import Foundation

enum TabLock: Equatable {
    case interaction
    case keyboard

    var sessionAttribute: String {
        switch self {
        case .interaction: iGhostVTSessionAttribute.interactionLock
        case .keyboard: iGhostVTSessionAttribute.keyboardLock
        }
    }

    init?(sessionAttribute: String?) {
        switch sessionAttribute {
        case iGhostVTSessionAttribute.interactionLock: self = .interaction
        case iGhostVTSessionAttribute.keyboardLock: self = .keyboard
        default: return nil
        }
    }

    var badgeTitle: String {
        switch self {
        case .interaction: String(localized: "Locked")
        case .keyboard: String(localized: "Keyboard Locked")
        }
    }
}

/// Separate observable object from `TerminalTab` so frequent terminal retitles do not
/// re-evaluate and rebuild open UIKit context menus while the terminal prints.
@MainActor
final class TabAttributes: ObservableObject {
    @Published var lock: TabLock?
    @Published var fontOffset = 0
    /// The session, once the tab has attached to it. Kept here so the context menu can check Move to New Window without
    /// observing `TerminalTab`.
    @Published var sessionID: UInt64?
    @Published private(set) var droppedFiles: [DroppedFile] = []

    static let droppedFileLimit = 10

    func noteDropped(paths: [String], isRemote: Bool) {
        guard !paths.isEmpty else { return }
        var files = droppedFiles
        for path in paths {
            files.removeAll { $0.path == path }
            files.insert(DroppedFile(path: path, isRemote: isRemote), at: 0)
        }
        droppedFiles = Array(files.prefix(Self.droppedFileLimit))
    }

    func keepDroppedFiles(of other: TabAttributes) {
        droppedFiles = other.droppedFiles
    }

    var isLocked: Bool {
        get { lock == .interaction }
        set { setLock(.interaction, on: newValue) }
    }

    var isKeyboardLocked: Bool {
        get { lock == .keyboard }
        set { setLock(.keyboard, on: newValue) }
    }

    private func setLock(_ kind: TabLock, on: Bool) {
        if on {
            lock = kind
        } else if lock == kind {
            lock = nil
        }
    }
}

struct DroppedFile: Equatable, Identifiable {
    let path: String
    let isRemote: Bool

    var id: String {
        path
    }

    var name: String {
        (path as NSString).lastPathComponent
    }

    var isAvailable: Bool {
        isRemote || FileManager.default.fileExists(atPath: path)
    }
}
