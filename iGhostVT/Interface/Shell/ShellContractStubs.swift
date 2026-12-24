//
//  ShellContractStubs.swift
//  iGhostVT
//

import UIKit

// The least that lets everything calling these compile. ios-window replaces this file with the real ones.

final class TerminalRootController: UIViewController {
    init(tabManager _: TabManager, interface _: WindowInterfaceState) {
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
final class FocusCoordinator {
    init(
        tabManager _: TabManager,
        interface _: WindowInterfaceState,
        isKeyboardVisible _: @escaping () -> Bool,
        isCovered _: @escaping () -> Bool,
    ) {}

    func restore() {}
    func restoreAfterTabSwitch(keyboardWasVisible _: Bool) {}
    func statusDidChange(_: TerminalSessionStore.Status) {}

    func focusForKeyPress() -> UIResponder? {
        nil
    }
}
