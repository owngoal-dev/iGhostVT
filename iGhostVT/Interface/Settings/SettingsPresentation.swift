//
//  SettingsPresentation.swift
//  iGhostVT
//

import SwiftUI

extension View {
    /// Presents `SettingsSheet` on iOS or opens `SettingsWindow` on Mac (immediately clearing the flag).
    func settingsPresentation(
        isPresented: Binding<Bool>,
        onDismiss: @escaping () -> Void = {},
    ) -> some View {
        #if targetEnvironment(macCatalyst)
            onChange(of: isPresented.wrappedValue) { shown in
                guard shown else { return }
                isPresented.wrappedValue = false
                SettingsWindow.open()
            }
        #else
            sheet(isPresented: isPresented, onDismiss: onDismiss) {
                SettingsSheet()
            }
        #endif
    }
}
