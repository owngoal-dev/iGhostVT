//
//  TabPasteboardItem.swift
//  iGhostVT
//

import AppKit

/// A tab on the drag pasteboard: the one place that writes it there and reads it back. The type is the app's own and
/// conforms to nothing, so no terminal takes it for text.
@MainActor
enum TabPasteboardItem {
    static let type = NSPasteboard.PasteboardType(TabItemType.type.identifier)

    /// What anything else dragged over a tab may be; resting there only brings the tab forward (`TabDragHover`).
    static let hoverTypes: [NSPasteboard.PasteboardType] =
        [.fileURL, .URL, .string, .html, .rtf, .png, .tiff, .pdf]
            + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    static func item(for tab: TerminalTab) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(tab.id.uuidString, forType: type)
        return item
    }

    static func isTab(_ info: NSDraggingInfo) -> Bool {
        info.draggingPasteboard.availableType(from: [type]) != nil
    }

    /// The tab is looked up by what the drag itself carries: it may have closed or moved since it was lifted.
    static func source(of info: NSDraggingInfo) -> TabWindowMove.Source? {
        info.draggingPasteboard.string(forType: type)
            .flatMap(UUID.init(uuidString:))
            .flatMap(TabWindowMove.source(ofTab:))
    }

    static func outcome(of info: NSDraggingInfo, in tabManager: TabManager) -> TabDrop {
        outcome(of: source(of: info), in: tabManager)
    }

    /// Lets the tab go in the slot of `neighbor`, or last.
    static func drop(
        _ info: NSDraggingInfo,
        in tabManager: TabManager,
        inSlotOf neighbor: TerminalTab? = nil,
    ) -> Bool {
        let source = source(of: info)
        switch outcome(of: source, in: tabManager) {
        case .reorder:
            guard let source, let slots = tabManager.slots(for: source.tab) else { return false }
            tabManager.moveTab(source.tab, toSlotOf: neighbor ?? tabManager.tabs[slots.upperBound])
            return true
        case .join:
            guard let source else { return false }
            TabWindowMove.merge(source, into: tabManager, inSlotOf: neighbor)
            return true
        case .refuse:
            return false
        }
    }

    private static func outcome(of source: TabWindowMove.Source?, in tabManager: TabManager) -> TabDrop {
        TabDrop(
            from: source?.window,
            to: tabManager,
            canChangeWindows: source.map { TabWindowMove.canMerge($0.tab) } ?? false,
        )
    }
}

extension TabManager {
    /// The slots a tab of this window can be dragged to: grouped by device, it stays among its device's.
    func slots(for tab: TerminalTab) -> ClosedRange<Int>? {
        guard tabs.contains(where: { $0 === tab }) else { return nil }
        return slots(ofDevice: tab.remoteHostID)
    }

    /// The slots that hold the tabs of a device, or all of them while the tabs are not grouped.
    func slots(ofDevice hostID: String?) -> ClosedRange<Int>? {
        let isGrouped = TabGrouping.isEnabled
        let slots = tabs.indices.filter { !isGrouped || tabs[$0].remoteHostID == hostID }
        guard let first = slots.first, let last = slots.last else { return nil }
        return first ... last
    }
}
