//
//  AppDelegate.swift
//  iGhostVT
//

import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// What the app was launched to open, until there is a window for it; nil from then on.
    private var urlsToOpen: [URL]? = []

    func applicationWillFinishLaunching(_: Notification) {
        UserDefaults.standard.register(defaults: [
            // A key held down repeats in a terminal; the accent menu would take it instead.
            "ApplePressAndHoldEnabled": false,
            // The View menu has the item already.
            "NSFullScreenMenuItemEverywhere": false,
        ])
        NSWindow.allowsAutomaticWindowTabbing = false
        MainMenu.install()
    }

    func applicationDidFinishLaunching(_: Notification) {
        if urlsToOpen?.isEmpty == false || launchOpensSomething {
            LaunchRequest.expect()
        }
        AppLifecycle.didLaunch()
        AppWindows.openWindow()
        let urls = urlsToOpen ?? []
        urlsToOpen = nil
        urls.forEach(open)
    }

    /// Whether another app's request started this one. Without an event to read, it may have.
    private var launchOpensSomething: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return true }
        return event.eventID != AEEventID(kAEOpenApplication)
    }

    func application(_: NSApplication, open urls: [URL]) {
        guard urlsToOpen == nil else {
            urlsToOpen?.append(contentsOf: urls)
            return
        }
        let windows = AppWindows.controllers.compactMap(\.window)
        if windows.isEmpty {
            // As at launch: the new window waits for what it was opened for before it starts a shell of its own.
            LaunchRequest.expect()
            AppWindows.openWindow()
        } else if windows.allSatisfy(\.isMiniaturized) {
            // In the Dock nobody would see it open.
            windows.first?.deminiaturize(nil)
        }
        urls.forEach(open)
    }

    private func open(_ url: URL) {
        if RelayImport.isConfiguration(url) {
            RelayImport.open(url, in: AppWindows.keyWindow)
            LaunchRequest.settle()
        } else if FontImport.isPackage(url) {
            FontImport.open(url, in: AppWindows.keyWindow)
            LaunchRequest.settle()
        } else {
            ShortcutBridge.handle(url)
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, AppWindows.controllers.isEmpty else { return true }
        AppWindows.openWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_: NSApplication) -> Bool {
        true
    }

    func applicationDidBecomeActive(_: Notification) {
        DaemonSessionDirectory.shared.refresh()
        AppWindows.controllers.forEach { $0.appBecameActive() }
    }

    func applicationDidResignActive(_: Notification) {
        RemoteTabLedger.save()
    }

    func applicationWillTerminate(_: Notification) {
        AppLifecycle.willTerminate()
    }

    // MARK: - Menu commands that need no terminal window

    @objc func showSettings(_: Any?) {
        SettingsWindow.open(showing: nil)
    }

    @objc func newWindow(_: Any?) {
        AppWindows.openWindow()
    }

    @objc func checkForUpdates(_: Any?) {
        UpdateCheck.shared.check()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(checkForUpdates(_:)) else { return true }
        let checker = UpdateCheck.shared
        menuItem.title = checker.menuTitle
        return checker.phase == .idle
    }
}
