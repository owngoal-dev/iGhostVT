//
//  TabMenu.swift
//  iGhostVT
//

import UIKit

/// `TabMenuModel` as UIKit menus.
@MainActor
enum TabMenu {
    static func menu(
        for tab: TerminalTab,
        in tabManager: TabManager,
        interface: WindowInterfaceState,
    ) -> UIMenu {
        UIMenu(children: sections(for: tab, in: tabManager, interface: interface))
    }

    /// The ⋯ menu: what opens something new, then the active tab's own menu.
    static func moreMenu(
        in tabManager: TabManager,
        interface: WindowInterfaceState,
        includesNewTab: Bool,
    ) -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak tabManager, weak interface] completion in
            // Answered at once, so the menu opens on its rows and never on Loading….
            MainActor.assumeIsolated {
                guard let tabManager, let interface else { return completion([]) }
                var opening: [UIMenuElement] = includesNewTab ? [newTab(in: tabManager)] : []
                if let newWindow = TabMenuModel.newWindowItem(in: tabManager) {
                    opening.append(element(newWindow))
                }
                var elements: [UIMenuElement] = opening.isEmpty ? [] : [group(opening)]
                if let tab = tabManager.activeTab {
                    elements += sections(for: tab, in: tabManager, interface: interface)
                }
                completion(elements)
            }
        }])
    }

    private static func sections(
        for tab: TerminalTab,
        in tabManager: TabManager,
        interface: WindowInterfaceState,
    ) -> [UIMenuElement] {
        TabMenuModel.sections(for: tab, in: tabManager, interface: interface).map { group($0.map(element)) }
    }

    private static func newTab(in tabManager: TabManager) -> UIMenuElement {
        NewTabDirectoryChoices.askRemoteDevices()
        let title = String(localized: "New Tab")
        let image = UIImage(systemName: "plus")
        guard !NewTabDirectoryChoices(tabManager: tabManager).isEmpty else {
            return UIAction(title: title, image: accented(image)) { [weak tabManager] _ in tabManager?.newTab() }
        }
        return UIMenu(
            title: title,
            image: accented(image),
            children: NewTabMenuElements.elements(tabManager: tabManager, onOpen: {}),
        )
    }

    private static func group(_ children: [UIMenuElement], title: String = "") -> UIMenu {
        UIMenu(title: title, options: .displayInline, children: children)
    }

    private static func element(_ item: TabMenuItem) -> UIMenuElement {
        // A row with no symbol, a dropped file, has no image either.
        var image = UIImage(systemName: item.symbol)
        if item.isDestructive {
            image = image?.withTintColor(.systemRed, renderingMode: .alwaysOriginal)
        } else if item.isEnabled {
            image = accented(image)
        }
        switch item.content {
        case let .submenu(title, items):
            let rows = items.map(element)
            return UIMenu(title: item.title, image: image, children: title.map { [group(rows, title: $0)] } ?? rows)
        case let .action(run):
            var attributes: UIMenuElement.Attributes = []
            if !item.isEnabled {
                attributes.insert(.disabled)
            }
            if item.isDestructive {
                attributes.insert(.destructive)
            }
            return UIAction(title: item.title, image: image, attributes: attributes, state: item.isOn ? .on : .off) { _ in
                run()
            }
        }
    }

    /// Since iOS 26 this menu's icons take the accent color. Not a disabled row's: a color of its own would not dim.
    /// It is the accent of the theme shown, whether the menu is light or dark: one from a bar looks as the bar does.
    private static func accented(_ image: UIImage?) -> UIImage? {
        guard #available(iOS 26.0, *) else { return image }
        let accent = InterfaceAccent.current
        let color = AppearancePreference.isDark ? accent.dark.color : accent.light.color
        return image?.withTintColor(color, renderingMode: .alwaysOriginal)
    }
}
