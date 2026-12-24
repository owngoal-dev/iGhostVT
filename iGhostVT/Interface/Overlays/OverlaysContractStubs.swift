//
//  OverlaysContractStubs.swift
//  iGhostVT
//

import UIKit

// The least that lets everything calling these compile. ios-overlays replaces this file with the real ones.

final class FindDockView: UIView {
    static let height: CGFloat = 44
    var search: TerminalSearch?

    init() {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class SessionStatusView: UIView {
    var isActive = false
    var isAwaitingClose = false
    var isCompact = false
    var contentInsets = UIEdgeInsets.zero

    init(tab _: TerminalTab, onCloseTab _: @escaping () -> Void) {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
enum TabMenu {
    static func menu(for _: TerminalTab, in _: TabManager, interface _: WindowInterfaceState) -> UIMenu {
        UIMenu()
    }

    static func moreMenu(in _: TabManager, interface _: WindowInterfaceState, includesNewTab _: Bool) -> UIMenu {
        UIMenu()
    }
}

@MainActor
enum NewTabControl {
    static func attach(to _: UIButton, tabManager _: TabManager, onOpen _: @escaping () -> Void) {}
}
