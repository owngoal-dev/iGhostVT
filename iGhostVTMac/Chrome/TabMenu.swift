//
//  TabMenu.swift
//  iGhostVT
//

import AppKit

/// `TabMenuModel` as an `NSMenu`. Built when it opens and left alone after that, so a busy terminal cannot disturb an
/// open menu.
@MainActor
enum TabMenu {
    static func menu(for tab: TerminalTab, in tabManager: TabManager, interface: WindowInterfaceState) -> NSMenu {
        menu(TabMenuModel.sections(for: tab, in: tabManager, interface: interface))
    }

    /// The ⋯ menu: the active tab's, under New Window.
    static func moreMenu(in tabManager: TabManager, interface: WindowInterfaceState) -> NSMenu {
        let window = TabMenuModel.newWindowItem(in: tabManager).map { [[$0]] } ?? []
        let tab = tabManager.activeTab.map {
            TabMenuModel.sections(for: $0, in: tabManager, interface: interface)
        } ?? []
        return menu(window + tab)
    }

    private static func menu(_ sections: [[TabMenuItem]]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for section in sections where !section.isEmpty {
            if menu.numberOfItems > 0 {
                menu.addItem(.separator())
            }
            section.map(item).forEach(menu.addItem)
        }
        return menu
    }

    private static func item(_ content: TabMenuItem) -> NSMenuItem {
        let item: NSMenuItem
        switch content.content {
        case let .action(action):
            item = ClosureMenuItem(content.title, action: action)
        case let .submenu(title, items):
            item = NSMenuItem(title: content.title, action: nil, keyEquivalent: "")
            let submenu = menu([items])
            if let title {
                submenu.insertItem(.header(title), at: 0)
            }
            item.submenu = submenu
        }
        item.state = content.isOn ? .on : .off
        item.isEnabled = content.isEnabled
        item.setSymbol(content.symbol, isDestructive: content.isDestructive)
        return item
    }
}

/// Holds what it does itself: whoever built the menu may be gone by the time an item is picked.
final class ClosureMenuItem: NSMenuItem {
    private let perform: @MainActor () -> Void

    init(_ title: String, action perform: @escaping @MainActor () -> Void) {
        self.perform = perform
        super.init(title: title, action: #selector(picked), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @MainActor
    @objc private func picked() {
        perform()
    }
}

extension NSMenuItem {
    /// A title over the items below it.
    static func header(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) {
            return .sectionHeader(title: title)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// Menus have no style of their own for an item that destroys something.
    func setSymbol(_ name: String, isDestructive: Bool = false) {
        var picture = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        if isDestructive {
            picture = picture?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
            attributedTitle = NSAttributedString(string: title, attributes: [
                .foregroundColor: NSColor.systemRed,
                .font: NSFont.menuFont(ofSize: 0),
            ])
        }
        image = picture
    }
}
