//
//  ChromeContractStubs.swift
//  iGhostVT
//

import AppKit

// The least that lets everything calling these compile. mac-chrome replaces this file with the real ones.

final class TabStripView: NSView {
    static let height: CGFloat = 43
    var leadingInset: CGFloat = 0

    init(tabManager _: TabManager, interface _: WindowInterfaceState) {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class SidebarListView: NSView {
    init(tabManager _: TabManager, interface _: WindowInterfaceState) {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class TabOverviewView: NSView {
    init(tabManager _: TabManager, interface _: WindowInterfaceState, onClose _: @escaping () -> Void) {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
enum TabMenu {
    static func menu(for _: TerminalTab, in _: TabManager, interface _: WindowInterfaceState) -> NSMenu {
        NSMenu()
    }

    static func moreMenu(in _: TabManager, interface _: WindowInterfaceState) -> NSMenu {
        NSMenu()
    }
}
