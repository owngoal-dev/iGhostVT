//
//  RemoteAccessActivity.swift
//  iGhostVT
//

import UIKit

/// Polls local remote-access status while active on iOS so the Live Activity stays up to date.
@MainActor
enum RemoteAccessActivity {
    static func start() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
            guard observers.isEmpty else { return }
            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main,
            ) { _ in
                MainActor.assumeIsolated { resume() }
            })
            observers.append(center.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main,
            ) { _ in
                MainActor.assumeIsolated {
                    poll?.cancel()
                    poll = nil
                }
            })
        #endif
    }

    static func note(_ status: RemoteAccessStatus) {
        SessionActivityController.shared.remoteAccess = status.isEnabled && !status.isUnavailable ? status : nil
        HostSessionWatcher.shared.update(status)
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
        private static var poll: Task<Void, Never>?
        private static var observers: [NSObjectProtocol] = []

        private static func resume() {
            poll?.cancel()
            poll = Task {
                while !Task.isCancelled {
                    let status = await RemoteAccessControl.status()
                    note(status)
                    guard status.isEnabled else { return }
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                }
            }
        }
    #endif
}
