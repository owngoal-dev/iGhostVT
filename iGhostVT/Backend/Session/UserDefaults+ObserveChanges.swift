//
//  UserDefaults+ObserveChanges.swift
//  iGhostVT
//

import Combine
import Foundation

extension UserDefaults {
    /// Emits on the main actor only when `read()` changes, deduplicating on the writer's thread.
    @MainActor
    static func observeChanges<Value: Equatable & Sendable>(
        _ read: @escaping @Sendable () -> Value,
        onChange: @escaping @MainActor (Value) -> Void,
    ) -> AnyCancellable {
        NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification)
            // `@Sendable` keeps this closure off the main actor: it runs on the writer's thread,
            // where a main-actor closure traps.
            .map { @Sendable _ in read() }
            .prepend(read())
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { value in
                MainActor.assumeIsolated { onChange(value) }
            }
    }
}
