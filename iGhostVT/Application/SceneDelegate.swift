//
//  SceneDelegate.swift
//  iGhostVT
//

import Combine
import UIKit
#if targetEnvironment(macCatalyst)
    import SwiftUI
#endif

/// One `TabManager` per window scene; scene teardown detaches tabs without killing daemon sessions.
@objc(SceneDelegate)
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    let tabManager = TabManager()
    private let interface = WindowInterfaceState()
    #if !GHOST_REMOTE
        private var agentObserver: AnyCancellable?
    #endif

    private static var hasConnectedWindow = false
    #if targetEnvironment(macCatalyst)
        /// Sessions already open when the first window connects (restored from the previous run).
        private static var restoredSessionIDs: Set<String> = []
    #endif
    private var isDiscarded = false

    var isOnlyWindow: Bool {
        AppWindows.tabManagers().allSatisfy { $0 === tabManager }
    }

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options: UIScene.ConnectionOptions,
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let isFirstWindow = !Self.hasConnectedWindow
        Self.hasConnectedWindow = true
        #if targetEnvironment(macCatalyst)
            if isFirstWindow {
                Self.restoredSessionIDs = Set(UIApplication.shared.openSessions.map(\.persistentIdentifier))
            }
            let isRestored = Self.restoredSessionIDs.remove(session.persistentIdentifier) != nil
            // The launch window claims all daemon sessions; discard extra restored windows
            // so they don't open empty beside it.
            if !isFirstWindow, isRestored {
                isDiscarded = true
                AppLog.info(.tabs, "closing a window restored beside the launch window")
                DispatchQueue.main.async {
                    UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
                }
                return
            }
        #endif
        tabManager.windowScene = windowScene
        // First window claims every leftover session rather than honoring a stale move activity.
        let moved = isFirstWindow ? nil : TabWindowMove.source(in: options.userActivities)
        tabManager.populate(moving: moved, isOnlyWindow: isOnlyWindow)
        #if targetEnvironment(macCatalyst)
            if moved != nil {
                pendingWindowOrigin = TabWindowMove.origin(in: options.userActivities)
            }
            if let titlebar = windowScene.titlebar {
                titlebar.titleVisibility = .hidden
                titlebar.toolbar = nil
                titlebar.separatorStyle = .none
            }
            capInitialWindowSize(windowScene)
        #endif
        let window = TerminalWindow(
            windowScene: windowScene,
            tabManager: tabManager,
            interface: interface,
        )
        #if targetEnvironment(macCatalyst)
            window.rootViewController = UIHostingController(
                rootView: RootView(tabManager: tabManager, interface: interface)
                    .interfaceTextSize()
                    .interfaceAccent()
                    .interfaceAppearance(),
            )
            WindowTranslucency.prepare(window)
        #else
            window.rootViewController = TerminalRootController(tabManager: tabManager, interface: interface)
        #endif
        window.makeKeyAndVisible()
        self.window = window
        // Later changes reach every open window; one that opens takes on what is set now.
        AppearancePreference.applyToWindows()
        InterfaceAccent.applyToWindows()

        #if !GHOST_REMOTE
            observeLaunchAgent()
        #endif
        for context in options.urlContexts {
            open(context.url)
        }
    }

    func scene(_: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        for context in contexts {
            open(context.url)
        }
    }

    private func open(_ url: URL) {
        if RelayImport.isConfiguration(url) {
            RelayImport.open(url, in: window)
            LaunchRequest.settle()
            return
        }
        if FontImport.isPackage(url) {
            FontImport.open(url, in: window)
            LaunchRequest.settle()
            return
        }
        #if GHOST_REMOTE
            LaunchRequest.settle()
        #else
            ShortcutBridge.handle(url)
        #endif
    }

    #if targetEnvironment(macCatalyst)
        /// Temporarily caps initial size while Catalyst creates the window, then lifts the cap
        /// once both active and framed so users can resize freely.
        private static let preferredWindowSize = CGSize(width: 1180, height: 780)
        private var windowSizeCap: CGSize?
        private var sceneIsActive = false
        private var windowHasFrame = false
        private var pendingWindowOrigin: CGPoint?

        private func capInitialWindowSize(_ windowScene: UIWindowScene) {
            guard let restrictions = windowScene.sizeRestrictions else { return }
            restrictions.minimumSize = CGSize(width: 620, height: 420)
            windowSizeCap = restrictions.maximumSize
            restrictions.maximumSize = Self.preferredWindowSize
        }

        private func liftWindowSizeCapIfReady(_ windowScene: UIWindowScene) {
            guard sceneIsActive, windowHasFrame,
                  let cap = windowSizeCap, let restrictions = windowScene.sizeRestrictions
            else { return }
            windowSizeCap = nil
            restrictions.maximumSize = cap
        }

        private func placeWindowIfPending(_ windowScene: UIWindowScene) {
            guard let origin = pendingWindowOrigin, CatalystWindowChrome.frame(of: windowScene) != nil else { return }
            pendingWindowOrigin = nil
            CatalystWindowChrome.placeWindow(of: windowScene, topLeft: origin)
            // Re-apply after AppKit finishes cascading the newly activated window.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.cascadeSettle) { [weak windowScene] in
                guard let windowScene else { return }
                CatalystWindowChrome.placeWindow(of: windowScene, topLeft: origin)
            }
        }

        private static let cascadeSettle: TimeInterval = 0.25

        @available(macCatalyst 16.0, *)
        func windowScene(_ windowScene: UIWindowScene, didUpdateEffectiveGeometry _: UIWindowScene.Geometry) {
            if !windowScene.effectiveGeometry.systemFrame.isEmpty {
                windowHasFrame = true
                liftWindowSizeCapIfReady(windowScene)
                placeWindowIfPending(windowScene)
            }
        }
    #else
        @available(iOS 26.0, *)
        func windowScene(_: UIWindowScene, didUpdateEffectiveGeometry _: UIWindowScene.Geometry) {
            geometryDidChange()
        }

        /// What tells of it before iOS 26.
        func windowScene(
            _: UIWindowScene,
            didUpdate _: UICoordinateSpace,
            interfaceOrientation _: UIInterfaceOrientation,
            traitCollection _: UITraitCollection,
        ) {
            geometryDidChange()
        }

        private func geometryDidChange() {
            (window?.rootViewController as? TerminalRootController)?.windowGeometryDidChange()
        }
    #endif

    #if !GHOST_REMOTE
        private func observeLaunchAgent() {
            agentObserver = tabManager.followLaunchAgent(isSceneActive: { [weak self] in
                #if targetEnvironment(macCatalyst)
                    self?.sceneIsActive == true
                #else
                    true
                #endif
            })
        }
    #endif

    func sceneDidDisconnect(_: UIScene) {
        // Nothing in a window that is gone may answer for it, and the Mac's `RootView` is held by these.
        interface.focusActiveTerminal = nil
        interface.willShowSwitcher = nil
        interface.didHideSwitcher = nil
        // Discarded launch windows hold no claim; detaching would release the launch window's claim.
        guard !isDiscarded else { return }
        tabManager.detachAllTabs()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard !isDiscarded else { return }
        #if targetEnvironment(macCatalyst)
            sceneIsActive = true
            if let windowScene = scene as? UIWindowScene {
                liftWindowSizeCapIfReady(windowScene)
                placeWindowIfPending(windowScene)
            }
        #else
            for tab in tabManager.tabs {
                tab.store.setSuppressingTerminalThemeReports(false)
                tab.store.refreshDesiredTheme()
            }
        #endif
        MacLaunchAgent.shared.refresh()
        guard MacLaunchAgent.shared.isReady else { return }
        tabManager.noteSceneActive()
        #if !targetEnvironment(macCatalyst)
            tabManager.activeTab?.store.syncThemeReport(force: true)
        #endif
    }

    func sceneWillEnterForeground(_: UIScene) {
        guard !isDiscarded else { return }
        // On the Mac this is not the person coming back: see `windowDidBecomeKey`.
        #if !targetEnvironment(macCatalyst)
            tabManager.armForegroundTakeover()
        #endif
        if AppEdition.isRemoteOnly {
            tabManager.retryFailedTabs()
        } else {
            DaemonSessionDirectory.shared.refresh()
            tabManager.reconnectRemoteTabs()
        }
    }

    #if targetEnvironment(macCatalyst)
        /// The person came to this window, from another app or another window. Its front tab alone may take its session
        /// back: armed too, one behind would do so whenever it came to the front, with nobody here.
        func windowDidBecomeKey() {
            guard !isDiscarded else { return }
            interface.didBecomeKey.send()
            tabManager.activeTab?.store.armForegroundTakeover()
            tabManager.activeTab?.store.syncThemeReport(force: true)
        }
    #endif

    func sceneDidEnterBackground(_: UIScene) {
        guard !isDiscarded else { return }
        #if !targetEnvironment(macCatalyst)
            for tab in tabManager.tabs {
                tab.store.setSuppressingTerminalThemeReports(true)
            }
        #endif
        RemoteTabLedger.save()
    }
}
