//
//  SidebarGroupStatusWatcher.swift
//  iGhostVT
//

import Combine
import Foundation

/// Subscribes only when the group's store list changes (subscribing in `body` would loop on `$status`'s initial emit).
@MainActor
final class SidebarGroupStatusWatcher: ObservableObject {
    enum Trouble: Equatable {
        case connecting
        case failed(String)
    }

    @Published private(set) var trouble: Trouble?
    private var subscription: AnyCancellable?

    func watch(_ stores: [TerminalSessionStore]) {
        subscription = Publishers.MergeMany(stores.map { $0.$status.map { _ in () } })
            // `$status` publishes on willSet: read the updated value on the next run-loop turn.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                MainActor.assumeIsolated { self?.update(stores) }
            }
        update(stores)
    }

    private func update(_ stores: [TerminalSessionStore]) {
        let statuses = stores.map(\.status)
        let failure = statuses.lazy.compactMap { status -> String? in
            if case let .failed(reason) = status {
                return reason
            }
            return nil
        }.first
        let found: Trouble? = if let failure {
            .failed(failure)
        } else if statuses.contains(.connecting) {
            .connecting
        } else {
            nil
        }
        if found != trouble {
            trouble = found
        }
    }
}
