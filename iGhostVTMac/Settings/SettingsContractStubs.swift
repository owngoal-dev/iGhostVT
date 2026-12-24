//
//  SettingsContractStubs.swift
//  iGhostVT
//

import AppKit

// The least that lets everything calling these compile. mac-settings replaces this file with the real ones.

@MainActor
enum SettingsWindow {
    static func open(showing _: SettingsPane?) {}

    static func isSettings(_: NSWindow) -> Bool {
        false
    }
}

/// The raw values are kept in `Settings.macPane`.
enum SettingsPane: String, CaseIterable {
    case general, appearance, keyboard, remote, configuration, advanced, about
}
