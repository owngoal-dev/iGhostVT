//
//  NewTabContractStubs.swift
//  iGhostVT
//

import AppKit

// The least that lets everything calling these compile. mac-chrome replaces this file with the real ones.

@MainActor
enum NewTabPopover {
    static func open(
        from _: NSView,
        edge _: NSRectEdge,
        tabManager _: TabManager,
        scope _: NewTabMenuScope,
        onOpen _: @escaping () -> Void,
    ) {}
}
