//
//  Welcome.swift
//  iGhostVT
//

import Foundation

/// The welcome: a few pages an iPhone or iPad shows once, before it opens a shell of its own accord. No Mac has one.
@MainActor
enum Welcome {
    #if os(macOS) || targetEnvironment(macCatalyst)
        private static let isOwed = false
    #else
        private static let seenVersionKey = "Welcome.seenVersion"
        /// Raise it when the welcome has changed enough to be shown again.
        private static let version = 1
        private static var isOwed = UserDefaults.standard.integer(forKey: seenVersionKey) < version

        /// Its last page has been confirmed.
        static func finish() {
            guard isOwed else { return }
            isOwed = false
            UserDefaults.standard.set(version, forKey: seenVersionKey)
            let actions = waiting
            waiting = []
            for action in actions {
                action()
            }
        }
    #endif

    private weak static var window: AnyObject?
    private static var waiting: [() -> Void] = []

    /// Whether `window` shows the welcome, or is about to. The first one to ask does; another may once that one is gone.
    static func belongs(to window: AnyObject?) -> Bool {
        guard isOwed, let window else { return false }
        if self.window == nil {
            self.window = window
        }
        return self.window === window
    }

    /// Runs `action` now, or once the welcome is over.
    static func afterwards(_ action: @escaping () -> Void) {
        if isOwed {
            waiting.append(action)
        } else {
            action()
        }
    }
}
