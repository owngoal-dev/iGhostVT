//
//  TabBarsContractStubs.swift
//  iGhostVT
//

import UIKit

// The least that lets everything calling these compile. ios-bars replaces this file with the real ones.

final class BottomBarView: UIView {
    static let height: CGFloat = 52

    init(tabManager _: TabManager, interface _: WindowInterfaceState) {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class TabStripView: UIView {
    static let height: CGFloat = 56
    var leadingInset: CGFloat = 0

    init(tabManager _: TabManager, interface _: WindowInterfaceState) {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class SideStripView: UIView {
    static let topReserve: CGFloat = 104
    var bottomInset: CGFloat = 0

    init(tabManager _: TabManager, interface _: WindowInterfaceState) {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
