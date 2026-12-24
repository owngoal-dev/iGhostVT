//
//  FindContractStubs.swift
//  iGhostVT
//

import AppKit

// The least that lets everything calling these compile. mac-chrome replaces this file with the real ones.

final class FindDockView: NSView {
    static let height: CGFloat = 34
    var search: TerminalSearch?

    init() {
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
