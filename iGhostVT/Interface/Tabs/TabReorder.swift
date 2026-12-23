//
//  TabReorder.swift
//  iGhostVT
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Tab drags between the slots of a tab list and between windows (built on iOS 15 `onDrag`/`onDrop`).
enum TabReorder {
    /// Process-private type conforming to nothing (declared in Info.plist) so `TerminalDropDelegate` ignores tab drags.
    static let itemType = UTType(exportedAs: "wiki.qaq.ighostvt.tab")

    /// Encodes the tab ID as a dynamic UTI so `dropEntered` can read it synchronously across macOS pasteboard bridges.
    @MainActor
    static func itemProvider(for tab: TerminalTab, in tabManager: TabManager) -> NSItemProvider {
        let provider = NSItemProvider()
        let payload = Data(tab.id.uuidString.utf8)
        for type in [itemType.identifier, identityType(for: tab)] {
            provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .ownProcess) { completion in
                completion(payload, nil)
                return nil
            }
        }
        if let activity = TabWindowMove.activity(for: tab, in: tabManager) {
            provider.registerObject(activity, visibility: .all)
        }
        return provider
    }

    /// Reads the dragged tab from the provider's type identifiers (macOS `onDrag` closures can fire out of order).
    @MainActor
    static func source(draggedIn info: DropInfo) -> TabWindowMove.Source? {
        let prefix = "\(itemType.identifier)."
        for provider in info.itemProviders(for: [itemType]) {
            for type in provider.registeredTypeIdentifiers where type.hasPrefix(prefix) {
                guard let id = UUID(uuidString: String(type.dropFirst(prefix.count))) else { continue }
                return TabWindowMove.source(ofTab: id)
            }
        }
        return nil
    }

    static func isTab(_ info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [itemType])
    }

    @MainActor
    static func outcome(of info: DropInfo, in tabManager: TabManager) -> TabDrop {
        outcome(of: source(draggedIn: info), in: tabManager)
    }

    @MainActor
    private static func outcome(of source: TabWindowMove.Source?, in tabManager: TabManager) -> TabDrop {
        TabDrop(
            from: source?.window,
            to: tabManager,
            canChangeWindows: source.map { TabWindowMove.canMerge($0.tab) } ?? false,
        )
    }

    /// Into the slot of `neighbor`, or last.
    @MainActor
    static func drop(_ info: DropInfo, in tabManager: TabManager, onSlotOf neighbor: TerminalTab? = nil) -> Bool {
        let source = source(draggedIn: info)
        let outcome = outcome(of: source, in: tabManager)
        if outcome == .join, let source {
            TabWindowMove.merge(source, into: tabManager, inSlotOf: neighbor)
        }
        return outcome != .refuse
    }

    private static func identityType(for tab: TerminalTab) -> String {
        "\(itemType.identifier).\(tab.id.uuidString)"
    }
}

/// Non-published cooldown shared by drop callbacks so live reorder updates don't trigger view redraws.
@MainActor
final class TabReorderPacing: ObservableObject {
    var lastSlotChange = Date.distantPast
}

enum TabDragStyle {
    case row
    case card

    var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: self == .row ? DS.Radius.m : DS.Radius.l, style: .continuous)
    }
}

/// Paints the theme background under sidebar rows so the lifted on-screen drag snapshot stays opaque in dark themes.
private struct TabSlotBackground: ViewModifier {
    let style: TabDragStyle
    @ObservedObject private var theme = AppTheme.shared
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        switch style {
        case .row:
            content.background(
                WindowTranslucency.isEnabled ? Color.clear : theme.background(for: colorScheme),
                in: style.shape,
            )
        case .card:
            content
        }
    }
}

extension View {
    func tabReorderable(
        _ tab: TerminalTab,
        in tabManager: TabManager,
        pacing: TabReorderPacing,
        preview: TabDragStyle,
    ) -> some View {
        modifier(TabSlotBackground(style: preview))
            .contentShape([.dragPreview, .contextMenuPreview], preview.shape)
            .onDrag {
                TabReorder.itemProvider(for: tab, in: tabManager)
            }
            .tabDropSlot(tab, in: tabManager, pacing: pacing)
    }

    /// A dragged tab takes this tab's slot; any other drag resting here brings the tab forward.
    func tabDropSlot(_ tab: TerminalTab, in tabManager: TabManager, pacing: TabReorderPacing) -> some View {
        onDrop(
            of: [TabReorder.itemType] + TabDragHover.types,
            delegate: TabReorderSlotDelegate(tab: tab, tabManager: tabManager, pacing: pacing),
        )
    }

    /// Pairs context menu and drag in OS-required order: iOS 27 needs drag inside menu to lift,
    /// while iOS 26 loses the drag press to the scroll view unless menu is inside drag.
    @ViewBuilder
    func tabMenuAndReorder(
        _ tab: TerminalTab,
        in tabManager: TabManager,
        pacing: TabReorderPacing,
        preview: TabDragStyle,
        window: UIWindow?,
    ) -> some View {
        #if targetEnvironment(macCatalyst)
            contextMenu { TabContextMenu(tab: tab, tabManager: tabManager, window: window) }
                .tabReorderable(tab, in: tabManager, pacing: pacing, preview: preview)
        #else
            if #available(iOS 27, *) {
                tabReorderable(tab, in: tabManager, pacing: pacing, preview: preview)
                    .contextMenu { TabContextMenu(tab: tab, tabManager: tabManager, window: window) }
            } else {
                contextMenu { TabContextMenu(tab: tab, tabManager: tabManager, window: window) }
                    .tabReorderable(tab, in: tabManager, pacing: pacing, preview: preview)
            }
        #endif
    }

    /// Accepts drops on container padding so the preview settles instead of springing back.
    func tabReorderContainer(_ tabManager: TabManager) -> some View {
        onDrop(of: [TabReorder.itemType], delegate: TabReorderEndDelegate(tabManager: tabManager, settlesOwnTabs: true))
    }

    /// A tab of another window let go anywhere else in this one joins it, last: a narrow window shows no tab list to
    /// aim at. This window's own springs back.
    func acceptsTabsFromOtherWindows(_ tabManager: TabManager) -> some View {
        onDrop(
            of: [TabReorder.itemType],
            delegate: TabReorderEndDelegate(tabManager: tabManager, settlesOwnTabs: false),
        )
    }
}

/// Handles both tab reordering and external drag-hover switching in one delegate so two `onDrop`s don't compete.
private struct TabReorderSlotDelegate: DropDelegate {
    let tab: TerminalTab
    let tabManager: TabManager
    let pacing: TabReorderPacing

    func validateDrop(info: DropInfo) -> Bool {
        !TabReorder.isTab(info) || TabReorder.outcome(of: info, in: tabManager) != .refuse
    }

    func dropEntered(info: DropInfo) {
        guard TabReorder.isTab(info) else { return TabDragHover.enter(tab, in: tabManager) }
        moveDraggedTabHere(info, force: true)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard TabReorder.isTab(info), TabReorder.outcome(of: info, in: tabManager) != .refuse else {
            return DropProposal(operation: .cancel)
        }
        // Catch slots that slid under a stationary pointer without firing dropEntered.
        moveDraggedTabHere(info, force: false)
        return DropProposal(operation: .move)
    }

    func dropExited(info _: DropInfo) {
        TabDragHover.leave(tab)
    }

    func performDrop(info: DropInfo) -> Bool {
        TabDragHover.leave(tab)
        return TabReorder.drop(info, in: tabManager, onSlotOf: tab)
    }

    private func moveDraggedTabHere(_ info: DropInfo, force: Bool) {
        guard let source = TabReorder.source(draggedIn: info), source.window === tabManager, source.tab.id != tab.id
        else { return }
        let now = Date()
        // Pace dropUpdated moves so mid-animation slot boundaries don't oscillate.
        guard force || now.timeIntervalSince(pacing.lastSlotChange) > 0.25 else { return }
        pacing.lastSlotChange = now
        tabManager.moveTab(source.tab, toSlotOf: tab)
    }
}

private struct TabReorderEndDelegate: DropDelegate {
    let tabManager: TabManager
    let settlesOwnTabs: Bool

    func validateDrop(info: DropInfo) -> Bool {
        switch TabReorder.outcome(of: info, in: tabManager) {
        case .reorder: settlesOwnTabs
        case .join: true
        case .refuse: false
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        validateDrop(info: info) && TabReorder.drop(info, in: tabManager)
    }
}
