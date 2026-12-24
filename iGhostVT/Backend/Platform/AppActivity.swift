//
//  AppActivity.swift
//  iGhostVT
//

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

enum AppActivity {
    #if os(macOS)
        static var didBecomeActive: Notification.Name {
            NSApplication.didBecomeActiveNotification
        }

        static var willResignActive: Notification.Name {
            NSApplication.willResignActiveNotification
        }

        @MainActor
        static var isActive: Bool {
            NSApp.isActive
        }
    #else
        static var didBecomeActive: Notification.Name {
            UIApplication.didBecomeActiveNotification
        }

        static var willResignActive: Notification.Name {
            UIApplication.willResignActiveNotification
        }

        /// The device was unlocked, so files under data protection read again.
        static var protectedDataDidBecomeAvailable: Notification.Name {
            UIApplication.protectedDataDidBecomeAvailableNotification
        }

        @MainActor
        static var isActive: Bool {
            UIApplication.shared.applicationState == .active
        }
    #endif
}
