//
//  ShareSheet.swift
//  iGhostVT
//

import AppKit

@MainActor
enum ShareSheet {
    static func present(_ url: URL, in window: PlatformWindow?) {
        guard let content = window?.contentView else { return }
        let middle = NSRect(x: content.bounds.midX, y: content.bounds.midY, width: 1, height: 1)
        NSSharingServicePicker(items: [url]).show(relativeTo: middle, of: content, preferredEdge: .minY)
    }
}
