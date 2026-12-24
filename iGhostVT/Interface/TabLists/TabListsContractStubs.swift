//
//  TabListsContractStubs.swift
//  iGhostVT
//

import UIKit

// The least that lets everything calling these compile. ios-lists replaces this file with the real ones.

final class SidebarListView: UIView {
    struct Insets: Equatable {
        var top: CGFloat = 0
        var leading: CGFloat = 0
        var safeBottom: CGFloat = 0
        var bottomGap: CGFloat?
        var footerLift: CGFloat = 0
        var listCover: CGFloat = 0
    }

    var insets = Insets()

    init(tabManager _: TabManager, interface _: WindowInterfaceState) {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class TabOverviewController: UIViewController {
    var onAppear: (() -> Void)?
    var onDisappear: (() -> Void)?

    init(tabManager _: TabManager, interface _: WindowInterfaceState, onClose _: @escaping () -> Void) {
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
enum TabDragItem {
    static func item(for _: TerminalTab, in _: TabManager) -> UIDragItem {
        UIDragItem(itemProvider: NSItemProvider())
    }

    static func outcome(of _: UIDropSession, in _: TabManager) -> TabDrop {
        .refuse
    }

    static func drop(_: UIDropSession, in _: TabManager, inSlotOf _: TerminalTab?) {}
}
