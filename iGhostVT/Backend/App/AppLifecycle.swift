//
//  AppLifecycle.swift
//  iGhostVT
//

import Combine
import Foundation
import GhosttyTerminal

/// What the app does as it starts and as it quits, whichever `AppDelegate` it has.
@MainActor
enum AppLifecycle {
    private static var colorObservations: Set<AnyCancellable> = []

    static func didLaunch() {
        // Start first so subsequent startup logs enter this launch's journal file.
        AppLog.start()
        GhosttyAppConfiguration.removeTemporaryFiles()
        #if !GHOST_REMOTE
            ExecutableWatch.start {
                if !UpdateNotice.shared.isRelaunching {
                    UpdateNotice.shared.isPending = true
                }
            }
            NetworkAccess.start()
        #endif
        TerminalFonts.shared.start(rescanningOn: AppActivity.didBecomeActive)
        #if os(iOS) && !targetEnvironment(macCatalyst) && !GHOST_REMOTE
            ConfigurationExport.start()
        #endif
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
        #if !GHOST_REMOTE
            RemoteAccessActivity.start()
            HostSessionWatcher.shared.start()
            ShortcutBridge.observeShowRequests()
        #endif
        followColorSettings()
    }

    private static func followColorSettings() {
        UserDefaults.observeChanges({ AppearancePreference.current }) { _ in
            AppearancePreference.applyToWindows()
            DispatchQueue.main.async {
                syncThemeReports()
            }
        }
        .store(in: &colorObservations)
        UserDefaults.observeChanges({ GhosttyAppConfiguration.customConfiguration }) { _ in
            InterfaceAccent.applyToWindows()
        }
        .store(in: &colorObservations)
        AppTheme.shared.didChange
            .sink { InterfaceAccent.applyToWindows() }
            .store(in: &colorObservations)
    }

    private static func syncThemeReports() {
        for manager in AppWindows.tabManagers() {
            for tab in manager.tabs {
                tab.store.refreshDesiredTheme()
            }
            manager.activeTab?.store.syncThemeReport()
        }
    }

    static func willTerminate() {
        GhosttyAppConfiguration.removeTemporaryFiles()
        RemoteTabLedger.save()
        TabManager.denyClipboardRequestsForQuit(AppWindows.tabManagers())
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
