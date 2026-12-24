//
//  AppCommandResponder.swift
//  iGhostVT
//

import Foundation

/// Main-menu actions resolved through the responder chain by the front terminal window.
@MainActor
@objc protocol AppCommandResponder {
    func newTab(_ sender: Any?)
    func newWindow(_ sender: Any?)
    func closeTab(_ sender: Any?)
    func closeWindow(_ sender: Any?)
    func exportTabText(_ sender: Any?)
    func showSettings(_ sender: Any?)
    func toggleTabSidebar(_ sender: Any?)
    func toggleTabSwitcher(_ sender: Any?)
    func increaseFontSize(_ sender: Any?)
    func decreaseFontSize(_ sender: Any?)
    func resetFontSize(_ sender: Any?)
    func clearScreen(_ sender: Any?)
    func showNextTab(_ sender: Any?)
    func showPreviousTab(_ sender: Any?)
    /// `propertyList` is the tab index, or `KeyShortcuts.lastTabIndex` for the last tab.
    func selectTab(_ sender: Any?)
    func toggleTabLock(_ sender: Any?)
    func toggleKeyboardLock(_ sender: Any?)
    func findInTerminal(_ sender: Any?)
    func findNextMatch(_ sender: Any?)
    func findPreviousMatch(_ sender: Any?)
    func findSelection(_ sender: Any?)
}
