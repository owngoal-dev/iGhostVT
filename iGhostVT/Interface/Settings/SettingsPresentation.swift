//
//  SettingsPresentation.swift
//  iGhostVT
//

import SwiftUI

extension View {
    /// Opens `SettingsWindow` on the Mac, immediately clearing the flag.
    func settingsPresentation(isPresented: Binding<Bool>) -> some View {
        #if targetEnvironment(macCatalyst)
            onChange(of: isPresented.wrappedValue) { shown in
                guard shown else { return }
                isPresented.wrappedValue = false
                SettingsWindow.open()
            }
        #else
            self
        #endif
    }
}
