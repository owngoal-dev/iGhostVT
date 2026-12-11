//
//  TabDragHover.swift
//  iGhostVT
//

import SwiftUI
import UniformTypeIdentifiers

/// Activates a tab after dwelling an external drag over it (never accepts drops or matches tab reorders).
@MainActor
enum TabDragHover {
    static let dwellNanoseconds: UInt64 = 400_000_000
    /// `.item` matches external drags while excluding `TabReorder.itemType`, which conforms to nothing.
    static let types: [UTType] = [.item]

    private static var pending: (tabID: UUID, switch: Task<Void, Never>)?

    static func answers(_ info: DropInfo) -> Bool {
        !info.hasItemsConforming(to: [TabReorder.itemType])
    }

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

struct TabDragHoverDelegate: DropDelegate {
    let tab: TerminalTab
    let tabManager: TabManager

    func validateDrop(info: DropInfo) -> Bool {
        TabDragHover.answers(info)
    }

    func dropEntered(info _: DropInfo) {
        TabDragHover.enter(tab, in: tabManager)
    }

    func dropUpdated(info _: DropInfo) -> DropProposal? {
        DropProposal(operation: .cancel)
    }

    func dropExited(info _: DropInfo) {
        TabDragHover.leave(tab)
    }

    func performDrop(info _: DropInfo) -> Bool {
        TabDragHover.leave(tab)
        return false
    }
}

extension View {
    func switchesOnDragHover(_ tab: TerminalTab, in tabManager: TabManager) -> some View {
        onDrop(of: TabDragHover.types, delegate: TabDragHoverDelegate(tab: tab, tabManager: tabManager))
    }
}
