//
//  LaunchRequest+Catalyst.swift
//  iGhostVT
//

import UIKit

#if targetEnvironment(macCatalyst)
    extension LaunchRequest {
        private static let openApplicationEventID: UInt32 = 0x6F61_7070

        nonisolated static func install() {
            NotificationCenter.default.addObserver(
                forName: Notification.Name("NSApplicationDidFinishLaunchingNotification"),
                object: nil,
                queue: nil,
            ) { _ in
                MainActor.assumeIsolated {
                    if launchOpensSomething {
                        expect()
                    }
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
    }
#endif
