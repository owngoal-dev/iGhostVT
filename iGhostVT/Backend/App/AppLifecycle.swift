//
//  AppLifecycle.swift
//  iGhostVT
//

import Foundation
import GhosttyTerminal

/// What the app does as it starts and as it quits, whichever `AppDelegate` it has.
@MainActor
enum AppLifecycle {
    static func didLaunch() {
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
    }

    static func willTerminate() {
        GhosttyAppConfiguration.removeTemporaryFiles()
        RemoteTabLedger.save()
        guard !AppEdition.isRemoteOnly else { return }
        if SessionKeepAlive.isEnabled {
            AppLog.info(.tabs, "quitting, keeping every session for the next launch to restore")
        } else {
            let local = TabManager.localSessionIDsForQuit(AppWindows.tabManagers())
            AppLog.info(.tabs, "quitting with Background Activities off, killing \(local.count) local session(s)")
            if !local.isEmpty {
                XPCDaemonTransport.closeSessionsForQuit(local)
            }
            TerminalFileStaging.removeAllFiles()
            SessionActivityController.endForQuit()
        }
    }
}
