//
//  TabDragItem.swift
//  iGhostVT
//

import UIKit
import UniformTypeIdentifiers

/// A tab in a system drag: how it is written into one, and what letting it go does.
@MainActor
enum TabDragItem {
    static func item(for tab: TerminalTab, in tabManager: TabManager) -> UIDragItem {
        let provider = NSItemProvider()
        let payload = Data(tab.id.uuidString.utf8)
        provider.registerDataRepresentation(
            forTypeIdentifier: TabItemType.type.identifier,
            visibility: .ownProcess,
        ) { completion in
            completion(payload, nil)
            return nil
        }
        // Let go at the edge of the screen, this opens a window for the tab.
        if let activity = TabWindowMove.activity(for: tab, in: tabManager) {
            provider.registerObject(activity, visibility: .all)
        }
        let item = UIDragItem(itemProvider: provider)
        item.localObject = tab.id
        return item
    }

    static func isTab(_ session: UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: [TabItemType.type.identifier])
    }

    static func outcome(of session: UIDropSession, in tabManager: TabManager) -> TabDrop {
        outcome(of: source(in: session), in: tabManager)
    }

    /// Into the slot of `neighbor`, or last. Returns the tab where it ended up: a joining one is a new tab here.
    @discardableResult
    static func drop(
        _ session: UIDropSession,
        in tabManager: TabManager,
        inSlotOf neighbor: TerminalTab?,
    ) -> TerminalTab? {
        guard let source = source(in: session) else { return nil }
        switch outcome(of: source, in: tabManager) {
        case .reorder:
            if let slot = neighbor ?? tabManager.tabs.last {
                tabManager.moveTab(source.tab, toSlotOf: slot)
            }
            return source.tab
        case .join:
            let known = Set(tabManager.tabs.map(\.id))
            TabWindowMove.merge(source, into: tabManager, inSlotOf: neighbor)
            return tabManager.tabs.first { !known.contains($0.id) }
        case .refuse:
            return nil
        }
    }

    /// Looked up at every call: the tab may close, or move, while it is dragged.
    private static func source(in session: UIDropSession) -> TabWindowMove.Source? {
        session.items.lazy.compactMap { $0.localObject as? UUID }.first
            .flatMap(TabWindowMove.source(ofTab:))
    }

    private static func outcome(of source: TabWindowMove.Source?, in tabManager: TabManager) -> TabDrop {
        TabDrop(
            from: source?.window,
            to: tabManager,
            canChangeWindows: source.map { TabWindowMove.canMerge($0.tab) } ?? false,
        )
    }
}

/// Follows a drag over the tabs of one list: a tab takes a slot, anything else brings the tab it rests on forward.
@MainActor
final class TabListDrop {
    private let tabManager: TabManager
    private weak var hovered: TerminalTab?

    init(tabManager: TabManager) {
        self.tabManager = tabManager
    }

    static func canHandle(_ session: UIDropSession) -> Bool {
        TabDragItem.isTab(session)
            || session.hasItemsConforming(toTypeIdentifiers: TabDragHover.types.map(\.identifier))
    }

    /// Nil when nothing may be let go here now.
    func update(_ session: UIDropSession, over tab: TerminalTab?) -> TabDrop? {
        guard TabDragItem.isTab(session) else {
            hover(over: tab)
            return nil
        }
        let outcome = TabDragItem.outcome(of: session, in: tabManager)
        return outcome == .refuse ? nil : outcome
    }

    func end() {
        hover(over: nil)
    }

    /// The tab whose slot a drop at `index` takes; nil past the last one.
    func neighbor(at index: Int?) -> TerminalTab? {
        index.flatMap { tabManager.tabs.indices.contains($0) ? tabManager.tabs[$0] : nil }
    }

    private func hover(over tab: TerminalTab?) {
        guard tab !== hovered else { return }
        if let hovered {
            TabDragHover.leave(hovered)
        }
        hovered = tab
        if let tab {
            TabDragHover.enter(tab, in: tabManager)
        }
    }
}
