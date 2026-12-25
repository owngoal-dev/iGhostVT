//
//  AppDelegate.swift
//  iGhostVT
//

import UIKit

@objc(AppDelegate)
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?,
    ) -> Bool {
        #if targetEnvironment(macCatalyst)
            SwiftUIBridge.install()
        #endif
        AppLifecycle.didLaunch()
        return true
    }

    func application(
        _: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions,
    ) -> UISceneConfiguration {
        #if targetEnvironment(macCatalyst)
            if SettingsWindow.isRequested(in: options.userActivities) {
                return UISceneConfiguration(name: SettingsWindow.configurationName, sessionRole: session.role)
            }
        #endif
        return UISceneConfiguration(name: "Default Configuration", sessionRole: session.role)
    }

    #if targetEnvironment(macCatalyst)
        @objc func showSettings(_: Any?) {
            SettingsWindow.open()
        }

        @objc func newWindow(_: Any?) {
            AppWindows.openWindow()
        }

        @objc func checkForUpdates(_: Any?) {
            UpdateCheck.shared.check()
        }

        override func validate(_ command: UICommand) {
            super.validate(command)
            guard command.action == #selector(checkForUpdates(_:)) else { return }
            let checker = UpdateCheck.shared
            command.title = checker.menuTitle
            command.attributes = checker.phase == .idle ? [] : .disabled
        }
    #endif

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        // Format's ⌘T (Show Fonts) would shadow New Tab.
        builder.remove(menu: .format)
        AppMenus.install(into: builder)
    }

    func applicationWillTerminate(_: UIApplication) {
        AppLifecycle.willTerminate()
    }
}
