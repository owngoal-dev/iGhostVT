//
//  LaunchRequest.swift
//  iGhostVT
//

import Foundation

@MainActor
enum LaunchRequest {
    private static var isExpected = false
    private static var deferred: [() -> Void] = []
    private static let patience: UInt64 = 1_000_000_000

    #if os(macOS) || targetEnvironment(macCatalyst)
        private static let openApplicationEventID: UInt32 = 0x6F61_7070

        nonisolated static func install() {
            NotificationCenter.default.addObserver(
                forName: Notification.Name("NSApplicationDidFinishLaunchingNotification"),
                object: nil,
                queue: nil,
            ) { _ in
                MainActor.assumeIsolated {
                    isExpected = launchOpensSomething
                }
            }
        }

        private static var launchOpensSomething: Bool {
            guard let managerClass = NSClassFromString("NSAppleEventManager") as? NSObject.Type,
                  let manager = managerClass.perform(NSSelectorFromString("sharedAppleEventManager"))?
                  .takeUnretainedValue() as? NSObject
            else { return false }
            guard let event = manager.value(forKey: "currentAppleEvent") as? NSObject else { return true }
            return (event.value(forKey: "eventID") as? NSNumber)?.uint32Value != openApplicationEventID
        }
    #endif

    static func afterwards(_ action: @escaping () -> Void) {
        guard isExpected else {
            action()
            return
        }
        deferred.append(action)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: patience)
            settle()
        }
    }

    static func settle() {
        isExpected = false
        let actions = deferred
        deferred = []
        for action in actions {
            action()
        }
    }
}
