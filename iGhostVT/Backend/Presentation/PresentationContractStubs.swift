//
//  PresentationContractStubs.swift
//  iGhostVT
//

import GhosttyTerminal

// The least that lets everything calling these compile. ios-overlays replaces this file with the real ones.

@MainActor
final class WindowPrompts {
    var isShowing: Bool {
        false
    }

    init(tabManager _: TabManager, window _: PlatformWindow, onAnswered _: @escaping () -> Void) {}
}

enum TerminalStatusContent {
    struct Card {
        let title: String
        let message: String
        let actions: [AlertAction]
    }

    case none
    case dim
    case pill(String)
    case notice(String)
    case transfer(ZmodemTransferInfo, waiting: String?)
    case card(Card)

    @MainActor
    init(
        store _: TerminalSessionStore,
        agent _: MacLaunchAgent,
        isAwaitingClose _: Bool,
        onCloseTab _: @escaping () -> Void,
    ) {
        self = .none
    }
}

struct TabMenuItem {
    enum Content {
        case action(@MainActor () -> Void)
        case submenu(title: String?, items: [TabMenuItem])
    }

    let title: String
    let symbol: String
    var isOn = false
    var isEnabled = true
    var isDestructive = false
    let content: Content
}

@MainActor
enum TabMenuModel {
    static func sections(for _: TerminalTab, in _: TabManager, interface _: WindowInterfaceState) -> [[TabMenuItem]] {
        []
    }

    static func newWindowItem(in _: TabManager) -> TabMenuItem? {
        nil
    }
}
