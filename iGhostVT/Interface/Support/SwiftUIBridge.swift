//
//  SwiftUIBridge.swift
//  iGhostVT
//

import SwiftUI

/// What only the SwiftUI interface needs from shared code. Goes away with it.

extension SessionKeepAlive {
    @MainActor
    static func toggleBinding(keepAlive: Binding<Bool>, heldByRemoteAccess: Bool) -> Binding<Bool> {
        Binding(
            get: { keepAlive.wrappedValue || heldByRemoteAccess },
            set: { keepAlive.wrappedValue = $0 },
        )
    }
}

#if !targetEnvironment(macCatalyst)
    extension LogViewerModel {
        func setBinding<T: Hashable>(
            _ keyPath: ReferenceWritableKeyPath<LogViewerModel, Set<T>>,
            member: T,
        ) -> Binding<Bool> {
            Binding(
                get: { self[keyPath: keyPath].contains(member) },
                set: { on in
                    if on {
                        self[keyPath: keyPath].insert(member)
                    } else {
                        self[keyPath: keyPath].remove(member)
                    }
                },
            )
        }

        var allCategoriesBinding: Binding<Bool> {
            Binding(
                get: { self.categories.isEmpty },
                set: { on in
                    if on {
                        self.categories = []
                    }
                },
            )
        }
    }
#endif
