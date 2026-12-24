//
//  SwiftUIBridge.swift
//  iGhostVT
//

import SwiftUI

/// What only the SwiftUI interface needs from shared code. Goes away with it.
@MainActor
enum SwiftUIBridge {
    /// Before the first window exists.
    static func install() {
        TabManager.animate = { motion, change in
            withAnimation(motion == .smooth ? DS.Motion.smooth : DS.Motion.structure, change)
        }
        TabManager.willRemoveLastTabs = { tabs in
            for tab in tabs where tab.hasTerminalFocus {
                _ = tab.terminalView?.resignFirstResponder()
            }
        }
        KeyboardState.animate = { animated, change in
            // UIKit's private keyboard spring (curve 7).
            let spring = Animation.interpolatingSpring(mass: 3, stiffness: 1000, damping: 500, initialVelocity: 0)
            withAnimation(animated ? spring : nil, change)
        }
    }
}

extension KeyboardState {
    var isVisible: Bool {
        cover.isVisible
    }

    var overlap: CGFloat {
        cover.overlap
    }

    var isUndocked: Bool {
        cover.isUndocked
    }

    var showsAccessoryBarOnly: Bool {
        cover.showsBarOnly
    }
}

extension KeyboardBarStore {
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard let from = source.first else { return }
        move(from: from, to: destination > from ? destination - 1 : destination)
    }
}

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
