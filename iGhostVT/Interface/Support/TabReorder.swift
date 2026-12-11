//
//  TabReorder.swift
//  iGhostVT
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Live drag-to-reorder for sidebar rows and switcher cards (built on iOS 15 `onDrag`/`onDrop`).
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
    static func tab(draggedIn info: DropInfo, from tabs: [TerminalTab]) -> TerminalTab? {
        let prefix = "\(itemType.identifier)."
        for provider in info.itemProviders(for: [itemType]) {
            for type in provider.registeredTypeIdentifiers where type.hasPrefix(prefix) {
                guard let id = UUID(uuidString: String(type.dropFirst(prefix.count))) else { continue }
                return tabs.first { $0.id == id }
            }
        }
        return nil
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
            .onDrop(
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
    func tabReorderContainer() -> some View {
        onDrop(of: [TabReorder.itemType], delegate: TabReorderEndDelegate())
    }
}

/// Handles both tab reordering and external drag-hover switching in one delegate so two `onDrop`s don't compete.
private struct TabReorderSlotDelegate: DropDelegate {
    let tab: TerminalTab
    let tabManager: TabManager
    let pacing: TabReorderPacing

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [TabReorder.itemType]) || TabDragHover.answers(info)
    }

    func dropEntered(info: DropInfo) {
        guard isReorder(info) else { return TabDragHover.enter(tab, in: tabManager) }
        moveDraggedTabHere(info, force: true)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard isReorder(info) else { return DropProposal(operation: .cancel) }
        // Catch slots that slid under a stationary pointer without firing dropEntered.
        moveDraggedTabHere(info, force: false)
        return DropProposal(operation: .move)
    }

    func dropExited(info _: DropInfo) {
        TabDragHover.leave(tab)
    }

    func performDrop(info: DropInfo) -> Bool {
        TabDragHover.leave(tab)
        return isReorder(info)
    }

    private func isReorder(_ info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [TabReorder.itemType])
    }

    private func moveDraggedTabHere(_ info: DropInfo, force: Bool) {
        guard let moving = TabReorder.tab(draggedIn: info, from: tabManager.tabs), moving.id != tab.id else { return }
        let now = Date()
        // Pace dropUpdated moves so mid-animation slot boundaries don't oscillate.
        guard force || now.timeIntervalSince(pacing.lastSlotChange) > 0.25 else { return }
        pacing.lastSlotChange = now
        tabManager.moveTab(moving, toSlotOf: tab)
    }
}

private struct TabReorderEndDelegate: DropDelegate {
    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [TabReorder.itemType])
    }

    func dropUpdated(info _: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info _: DropInfo) -> Bool {
        true
    }
}
