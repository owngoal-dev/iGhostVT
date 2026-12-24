//
//  TabDragHover.swift
//  iGhostVT
//

import Foundation
import UniformTypeIdentifiers

/// Activates a tab after dwelling an external drag over it (never accepts drops or matches tab reorders).
@MainActor
enum TabDragHover {
    static let dwellNanoseconds: UInt64 = 400_000_000
    /// `.item` matches external drags while excluding `TabReorder.itemType`, which conforms to nothing.
    static let types: [UTType] = [.item]

    private static var pending: (tabID: UUID, switch: Task<Void, Never>)?

    static func enter(_ tab: TerminalTab, in tabManager: TabManager) {
        guard pending?.tabID != tab.id else { return }
        pending?.switch.cancel()
        let switchTab = Task { @MainActor [weak tab, weak tabManager] in
            try? await Task.sleep(nanoseconds: dwellNanoseconds)
            guard !Task.isCancelled, let tab, let tabManager else { return }
            pending = nil
            tabManager.activate(tab)
        }
        pending = (tab.id, switchTab)
    }

    static func leave(_ tab: TerminalTab) {
        guard let pending, pending.tabID == tab.id else { return }
        pending.switch.cancel()
        self.pending = nil
    }
}
