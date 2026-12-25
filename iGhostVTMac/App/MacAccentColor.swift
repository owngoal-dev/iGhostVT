//
//  MacAccentColor.swift
//  iGhostVT
//

import AppKit
import ObjectiveC

/// Overrides `+[NSColor controlAccentColor]` and `-[NSApplication _setAccentColor:]` with the terminal theme's accent:
/// menus, focus rings and system controls take their colour from nowhere else.
@MainActor
enum MacAccentColor {
    /// AppKit asks for the accent on its own drawing threads.
    private nonisolated static let lock = NSLock()
    private nonisolated(unsafe) static var override: NSColor?
    private static var current: InterfaceAccent.Pair?
    private static var applicationAccent: InterfaceAccent.Pair?

    /// Runs ahead of `NSApplication.shared`, which this must not create.
    static func install() {
        let selector = #selector(getter: NSColor.controlAccentColor)
        guard let metaclass = object_getClass(NSColor.self),
              let method = class_getClassMethod(NSColor.self, selector)
        else { return }
        typealias Original = @convention(c) (AnyObject, Selector) -> NSColor
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let replacement: @convention(block) (AnyObject) -> NSColor = { target in
            chosen ?? original(target, selector)
        }
        class_replaceMethod(
            metaclass,
            selector,
            imp_implementationWithBlock(replacement),
            method_getTypeEncoding(method),
        )
        adopt(InterfaceAccent.current)
    }

    static func update(_ accent: InterfaceAccent.Pair) {
        let changed = accent != current
        if changed {
            adopt(accent)
        }
        let setter = NSSelectorFromString("_setAccentColor:")
        if applicationAccent != accent, let application = NSApp, application.responds(to: setter) {
            applicationAccent = accent
            application.perform(setter, with: chosen)
        }
        guard changed else { return }
        NotificationCenter.default.post(name: NSColor.systemColorsDidChangeNotification, object: nil)
    }

    private static func adopt(_ accent: InterfaceAccent.Pair) {
        current = accent
        let light = color(accent.light)
        let dark = color(accent.dark)
        let dynamic = NSColor(name: nil) { @Sendable appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
        lock.lock()
        override = dynamic
        lock.unlock()
    }

    private nonisolated static var chosen: NSColor? {
        lock.lock()
        defer { lock.unlock() }
        return override
    }

    private static func color(_ rgb: InterfaceAccent.RGB) -> NSColor {
        NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }
}
