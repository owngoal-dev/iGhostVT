//
//  InterfaceTextSizeModifier.swift
//  iGhostVT
//

import SwiftUI

/// Injects `interfaceTextScale` at each `UIHostingController` root (fresh hosting controllers reset the environment).
private struct InterfaceTextSizeModifier: ViewModifier {
    @AppStorage(InterfaceTextSize.key) private var step = 0

    func body(content: Content) -> some View {
        content
            .font(DS.Font.body)
            .environment(\.interfaceTextScale, scale)
    }

    // Mac-only stepper: iOS follows Dynamic Type and ignores legacy stored steps.
    private var scale: CGFloat {
        #if targetEnvironment(macCatalyst)
            InterfaceTextSize.scale(step: step)
        #else
            1
        #endif
    }
}

extension EnvironmentValues {
    @Entry var interfaceTextScale: CGFloat = 1
}

extension View {
    func interfaceTextSize() -> some View {
        modifier(InterfaceTextSizeModifier())
    }
}
