//
//  PlatformTypes.swift
//  iGhostVT
//

#if os(macOS)
    import AppKit

    typealias PlatformWindow = NSWindow
    typealias PlatformImage = NSImage
    typealias PlatformColor = NSColor
#else
    import UIKit

    typealias PlatformWindow = UIWindow
    typealias PlatformImage = UIImage
    typealias PlatformColor = UIColor
#endif

@MainActor
func openInSystem(_ url: URL) {
    #if os(macOS)
        NSWorkspace.shared.open(url)
    #else
        UIApplication.shared.open(url)
    #endif
}

@MainActor
func copyToPasteboard(_ text: String) {
    #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    #else
        UIPasteboard.general.string = text
    #endif
}
