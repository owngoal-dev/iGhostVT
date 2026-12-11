//
//  InputSourceSwitch.swift
//  iGhostVT
//

import Foundation

/// Whether Control-Space switches hardware keyboard input sources on iOS instead of sending NUL.
enum InputSourceSwitch {
    static let key = "Keyboard.controlSpaceSwitchesInputSource"
    static let defaultValue = true

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue
    }
}
