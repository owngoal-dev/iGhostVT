import AppKit

/// Only what SystemAlert.swift names.
enum AppLog {
    enum Category { case app }
    static func warning(_: Category, _ text: String) {
        print("  log: \(text)")
    }
}

/// A program that is not in front has no key window, and AppKit gives it no keys. This one says it is, and hands its keys
/// first to those who listen in on them, then to the window.
@MainActor
enum Front {
    private typealias Listener = @convention(block) (NSEvent) -> NSEvent?

    weak static var window: NSWindow?
    private static var listeners: [ObjectIdentifier: (token: NSObject, listener: Listener)] = [:]

    static func pretend() {
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        // Every window: a sheet has its default button from before it is on its window.
        replace(#selector(getter: NSWindow.isKeyWindow), of: NSWindow.self, with: yes)
        let key: @convention(block) (AnyObject) -> NSWindow? = { _ in
            MainActor.assumeIsolated {
                window.map { front in sequence(first: front, next: { $0.attachedSheet }).reduce(front) { $1 } }
            }
        }
        replace(#selector(getter: NSApplication.keyWindow), of: NSApplication.self, with: key)
        let add: @convention(block) (AnyObject, UInt64, @escaping Listener) -> NSObject = { _, _, listener in
            let token = NSObject()
            nonisolated(unsafe) let entry = (token, listener)
            MainActor.assumeIsolated { listeners[ObjectIdentifier(token)] = entry }
            return token
        }
        let events: AnyClass = object_getClass(NSEvent.self)!
        replace(#selector(NSEvent.addLocalMonitorForEvents(matching:handler:)), of: events, with: add)
        let remove: @convention(block) (AnyObject, NSObject) -> Void = { _, token in
            let id = ObjectIdentifier(token)
            MainActor.assumeIsolated { listeners[id] = nil }
        }
        replace(#selector(NSEvent.removeMonitor(_:)), of: events, with: remove)
    }

    static func send(_ event: NSEvent) {
        var heard: NSEvent? = event
        for (_, listener) in listeners.values {
            heard = heard.flatMap(listener)
        }
        if let heard {
            heard.window?.sendEvent(heard)
        }
    }

    static var isListening: Bool {
        !listeners.isEmpty
    }

    private static func replace(_ selector: Selector, of type: AnyClass, with body: Any) {
        method_setImplementation(class_getInstanceMethod(type, selector)!, imp_implementationWithBlock(body))
    }
}
