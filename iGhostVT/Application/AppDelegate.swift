//
//  AppDelegate.swift
//  iGhostVT
//

import GhosttyTerminal
import UIKit

@objc(AppDelegate)
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?,
    ) -> Bool {
        // Start first so subsequent startup logs enter this launch's journal file.
        AppLog.start()
        GhosttyAppConfiguration.removeTemporaryFiles()
        if !AppEdition.isRemoteOnly {
            ExecutableWatch.start {
                if !UpdateNotice.shared.isRelaunching {
                    UpdateNotice.shared.isPending = true
                }
            }
        }
        NetworkAccess.start()
        NetworkPathWatcher.shared.start()
        RemoteBackgroundGrace.install()
        TerminalDebugLog.sink = { message in
            AppLog.verbose(.ghostty, message)
        }
        // Keep input/output tracing off by default so keystrokes are never logged.
        TerminalDebugLog.enable([.lifecycle, .metrics])
        DetailedTerminalLog.apply(UserDefaults.standard.bool(forKey: DetailedTerminalLog.key))
        RemoteDeviceIdentity.noteSystemName()
        RelayConfigurationStore.observeExternalChanges()
        // Only browse when paired so fresh launches don't trigger the local-network prompt.
        RemoteHostDirectory.shared.startIfPaired()
        RemoteSessionCatalog.shared.start()
        if !AppEdition.isRemoteOnly {
            RemoteAccessActivity.start()
            HostSessionWatcher.shared.start()
            ShortcutBridge.observeShowRequests()
        }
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
            TerminalWindow.requestNewWindow()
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
        GhosttyAppConfiguration.removeTemporaryFiles()
        RemoteTabLedger.save(ShortcutBridge.tabManagers())
        guard !AppEdition.isRemoteOnly else { return }
        if SessionKeepAlive.isEnabled {
            AppLog.info(.tabs, "quitting, keeping every session for the next launch to restore")
        } else {
            let local = TabManager.localSessionIDsForQuit(ShortcutBridge.tabManagers())
            AppLog.info(.tabs, "quitting with Background Activities off, killing \(local.count) local session(s)")
            if !local.isEmpty {
                XPCDaemonTransport.closeSessionsForQuit(local)
            }
            TerminalFileStaging.removeAllFiles()
            SessionActivityController.endForQuit()
        }
    }
}

/// Controls whether local daemon sessions survive app termination; forced on while remote access is enabled.
enum SessionKeepAlive {
    static let key = "Session.keepAlive"
    /// Cached from `HostSessionWatcher` so quit can decide synchronously without querying the daemon.
    static let remoteAccessKey = "Session.remoteAccessOn"

    static var isEnabled: Bool {
        isHeldByRemoteAccess || (UserDefaults.standard.object(forKey: key) as? Bool ?? true)
    }

    static var isHeldByRemoteAccess: Bool {
        UserDefaults.standard.bool(forKey: remoteAccessKey)
    }

    static func noteRemoteAccess(_ isOn: Bool) {
        guard isOn != isHeldByRemoteAccess else { return }
        UserDefaults.standard.set(isOn, forKey: remoteAccessKey)
    }
}

/// Controls whether a cold-launched window opens a fresh local shell when there is nothing to resume.
enum SessionLaunch {
    static let key = "Session.openAtLaunch"

    static var opensNewSession: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
