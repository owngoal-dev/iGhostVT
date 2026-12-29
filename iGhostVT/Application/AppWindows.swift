//
//  AppWindows.swift
//  iGhostVT
//

import UIKit

/// The app's terminal windows, one per scene; the native Mac app has its own type of this name.
@MainActor
enum AppWindows {
    static var supportsMultipleWindows: Bool {
        UIApplication.shared.supportsMultipleScenes
    }

    /// Every terminal window's tabs, frontmost first. A window closed as soon as it connected has no scene.
    static func tabManagers() -> [TabManager] {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .sorted { rank($0) < rank($1) }
            .compactMap { ($0.delegate as? SceneDelegate)?.tabManager }
            .filter { $0.windowScene != nil }
    }

    private static func rank(_ scene: UIWindowScene) -> Int {
        // Every window on a Mac screen is `foregroundActive` at once; the one in front is the key window.
        #if targetEnvironment(macCatalyst)
            if scene.keyWindow?.hasKeyboard == true {
                return 0
            }
        #endif
        switch scene.activationState {
        case .foregroundActive: return 1
        case .foregroundInactive: return 2
        case .background: return 3
        case .unattached: return 4
        @unknown default: return 5
        }
    }

    /// Whether the window is still on screen, so an alert in it would be seen.
    static func isFront(_ window: PlatformWindow) -> Bool {
        window.windowScene.map(isOnScreen) ?? false
    }

    private static func isOnScreen(_ scene: UIWindowScene) -> Bool {
        scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive
    }

    static var keyWindow: PlatformWindow? {
        let windows = UIApplication.shared.connectedWindows
        return windows.first(where: \.hasKeyboard) ?? windows.first(where: \.isKeyWindow)
    }

    static func bringForward(_ tabManager: TabManager) {
        guard let scene = tabManager.windowScene else { return }
        UIApplication.shared.requestSceneSessionActivation(
            scene.session,
            userActivity: nil,
            options: forwardOptions(for: scene),
            errorHandler: nil,
        )
    }

    /// iPadOS 26 takes the current window off the screen when it, or nobody, is named as asking for another. A window
    /// already on screen asks for itself, and both stay.
    private static func forwardOptions(for scene: UIWindowScene) -> UIScene.ActivationRequestOptions? {
        #if targetEnvironment(macCatalyst)
            return nil
        #else
            guard isOnScreen(scene) else { return nil }
            let options = UIScene.ActivationRequestOptions()
            options.requestingScene = scene
            return options
        #endif
    }

    static func openWindow() {
        guard supportsMultipleWindows else { return }
        UIApplication.shared.requestSceneSessionActivation(
            nil,
            userActivity: nil,
            options: nil,
            errorHandler: nil,
        )
    }

    /// A new window for `tab`, its top left corner at `origin`.
    static func openWindow(for tab: TerminalTab, from tabManager: TabManager, at origin: CGPoint?) {
        guard let activity = TabWindowMove.activity(for: tab, in: tabManager, at: origin) else { return }
        let options = UIScene.ActivationRequestOptions()
        options.requestingScene = tabManager.windowScene
        UIApplication.shared.requestSceneSessionActivation(
            nil,
            userActivity: activity,
            options: options,
            errorHandler: { error in
                AppLog.error(.tabs, "new window for tab \(tab.id) refused: \(error.localizedDescription)")
            },
        )
    }

    static func closeWindow(of tabManager: TabManager) {
        guard let scene = tabManager.windowScene else { return }
        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
    }

    /// Settings ▸ Remote Access, over `tabManager`'s window or the one in front.
    static func showRemoteAccess(in tabManager: TabManager?) {
        #if targetEnvironment(macCatalyst)
            SettingsWindow.open(showing: .remote)
        #else
            let scene = (tabManager ?? tabManagers().first)?.windowScene
            scene?.windows.lazy.compactMap { $0 as? TerminalWindow }.first?.interface.showSettings(.remoteAccess)
        #endif
    }

    /// Where Settings has the terminal's font.
    static func showFonts(in window: PlatformWindow?) {
        #if targetEnvironment(macCatalyst)
            SettingsWindow.open(showing: .appearance)
        #else
            (window as? TerminalWindow)?.interface.showSettings(.font)
        #endif
    }

    static func rebuildMenus() {
        UIMenuSystem.main.setNeedsRebuild()
    }
}

extension UIApplication {
    /// Every window of every connected scene.
    var connectedWindows: [UIWindow] {
        connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
    }
}
