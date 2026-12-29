//
//  SettingsWindow.swift
//  iGhostVT
//

import SwiftUI
import UIKit

#if targetEnvironment(macCatalyst)

    /// Single-instance Mac settings scene (`configurationName` in Info.plist), opened or brought forward via `open()`.
    @MainActor
    enum SettingsWindow {
        static let configurationName = "Settings"
        static let activityType = "wiki.qaq.ighostvt.settings"

        static func isSettings(_ session: UISceneSession) -> Bool {
            session.configuration.name == configurationName
        }

        static func isRequested(in activities: Set<NSUserActivity>) -> Bool {
            activities.contains { $0.activityType == activityType }
        }

        /// The window up now, which shows a requested pane straight away.
        fileprivate static weak var current: SettingsSceneDelegate?
        /// A pane asked for before the window was up, taken as it connects.
        fileprivate static var requestedPane: MacSettingsPane?

        /// Opens the settings window, or brings the open one forward —
        /// showing `pane` when one is named, the last one shown otherwise.
        static func open(showing pane: MacSettingsPane? = nil) {
            if let pane {
                if let current {
                    current.show(pane)
                } else {
                    requestedPane = pane
                }
            }
            let existing = UIApplication.shared.openSessions.first(where: isSettings)
            UIApplication.shared.requestSceneSessionActivation(
                existing,
                userActivity: NSUserActivity(activityType: activityType),
                options: nil,
            ) { error in
                AppLog.error(.app, "settings window did not open: \(error)")
            }
        }
    }

    /// Settings window scene delegate: preference toolbar pane switcher and pane-fitted window sizing.
    @objc(SettingsSceneDelegate)
    final class SettingsSceneDelegate: UIResponder, UIWindowSceneDelegate, NSToolbarDelegate {
        var window: UIWindow?
        private let container = SettingsContainerController()
        private var pane: MacSettingsPane = .general

        private static let selectedPaneKey = "Settings.macPane"

        func scene(
            _ scene: UIScene,
            willConnectTo session: UISceneSession,
            options: UIScene.ConnectionOptions,
        ) {
            guard let windowScene = scene as? UIWindowScene else { return }
            // Discard macOS state-restored Settings windows at launch, requesting a terminal if none remain.
            guard SettingsWindow.isRequested(in: options.userActivities) else {
                let others = UIApplication.shared.openSessions.filter { !SettingsWindow.isSettings($0) }
                if others.isEmpty {
                    AppWindows.openWindow()
                }
                DispatchQueue.main.async {
                    UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
                }
                return
            }
            if let stored = UserDefaults.standard.string(forKey: Self.selectedPaneKey),
               let pane = MacSettingsPane(rawValue: stored)
            {
                self.pane = pane
            }
            if let requested = SettingsWindow.requestedPane {
                pane = requested
                SettingsWindow.requestedPane = nil
            }
            SettingsWindow.current = self

            if let titlebar = windowScene.titlebar {
                let toolbar = NSToolbar(identifier: "settings")
                toolbar.delegate = self
                toolbar.displayMode = .iconAndLabel
                toolbar.allowsUserCustomization = false
                titlebar.toolbar = toolbar
                titlebar.toolbarStyle = .preference
                titlebar.titleVisibility = .visible
            }
            if #available(macCatalyst 16.0, *) {
                windowScene.sizeRestrictions?.allowsFullScreen = false
            }

            container.onSizeChange = { [weak self] in self?.fit() }
            let window = SettingsHostWindow(windowScene: windowScene)
            window.rootViewController = container
            window.makeKeyAndVisible()
            self.window = window
            show(pane)
        }

        /// Handles relay files, fonts and `ighostvt://` URLs routed to this window when key.
        func scene(_: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
            for context in contexts {
                if RelayImport.isConfiguration(context.url) {
                    RelayImport.open(context.url, in: window)
                } else if FontImport.isPackage(context.url) {
                    FontImport.open(context.url, in: window)
                } else {
                    ShortcutBridge.handle(context.url)
                }
            }
        }

        // MARK: - Panes

        fileprivate func show(_ pane: MacSettingsPane) {
            self.pane = pane
            UserDefaults.standard.set(pane.rawValue, forKey: Self.selectedPaneKey)
            window?.windowScene?.title = pane.title
            window?.windowScene?.titlebar?.toolbar?.selectedItemIdentifier = Self.identifier(of: pane)
            container.show(pane)
        }

        /// A fit waiting for the next turn of the main queue.
        private var isFitPending = false

        /// Pins min/max window size to the pane height plus toolbar inset.
        /// Deferred via `DispatchQueue.main.async` because resizing inside an AppKit layout pass throws on re-entrant layout.
        private func fit() {
            guard !isFitPending else { return }
            isFitPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                isFitPending = false
                applyFit()
            }
        }

        private func applyFit() {
            guard let window,
                  let restrictions = window.windowScene?.sizeRestrictions,
                  let height = container.paneHeight
            else { return }
            let size = CGSize(
                width: SettingsContainerController.width,
                height: height + window.safeAreaInsets.top,
            )
            guard restrictions.minimumSize != size || restrictions.maximumSize != size else { return }
            // Each bound moves out of the other's way first, or the window
            // clamps to the old one.
            if size.height > restrictions.maximumSize.height {
                restrictions.maximumSize = size
                restrictions.minimumSize = size
            } else {
                restrictions.minimumSize = size
                restrictions.maximumSize = size
            }
        }

        @objc private func selectPane(_ sender: NSToolbarItem) {
            guard let pane = MacSettingsPane(rawValue: sender.itemIdentifier.rawValue) else { return }
            show(pane)
        }

        private static func identifier(of pane: MacSettingsPane) -> NSToolbarItem.Identifier {
            NSToolbarItem.Identifier(pane.rawValue)
        }

        // MARK: - NSToolbarDelegate

        func toolbar(
            _: NSToolbar,
            itemForItemIdentifier identifier: NSToolbarItem.Identifier,
            willBeInsertedIntoToolbar _: Bool,
        ) -> NSToolbarItem? {
            guard let pane = MacSettingsPane(rawValue: identifier.rawValue) else { return nil }
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.image = UIImage(systemName: pane.symbol)
            item.label = pane.title
            item.target = self
            item.action = #selector(selectPane(_:))
            return item
        }

        func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
            MacSettingsPane.allCases.map(Self.identifier(of:))
        }

        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            toolbarDefaultItemIdentifiers(toolbar)
        }

        func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            toolbarDefaultItemIdentifiers(toolbar)
        }
    }

    /// Hosts the active pane at fixed `width`, pinned to the top under the toolbar so height updates clip downward.
    /// Height changes arrive via `preferredContentSizeDidChange` without reading SwiftUI frames.
    final class SettingsContainerController: UIViewController {
        /// The width every pane is laid out at, in the app's points.
        static let width: CGFloat = 680

        /// The pane's height or the toolbar's moved; the window follows.
        var onSizeChange: (() -> Void)?

        /// The selected pane's height, once it has one.
        private(set) var paneHeight: CGFloat?

        private var child: UIHostingController<AnyView>?
        private var heightConstraint: NSLayoutConstraint?

        override func viewDidLoad() {
            super.viewDidLoad()
            // `systemBackground` matches native Mac settings windows on Catalyst; grouped background is iOS grey.
            view.backgroundColor = .systemBackground
            view.clipsToBounds = true
        }

        func show(_ pane: MacSettingsPane) {
            if let child {
                child.willMove(toParent: nil)
                child.view.removeFromSuperview()
                child.removeFromParent()
            }
            let content = Group {
                if let height = pane.fixedHeight {
                    pane.content
                        .frame(width: Self.width, height: height)
                } else {
                    pane.content
                        .frame(width: Self.width)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .interfaceTextSize()
            .interfaceAccent()
            .interfaceAppearance()
            let child = UIHostingController(rootView: AnyView(content))
            if #available(macCatalyst 16.0, *) {
                child.sizingOptions = .preferredContentSize
            }
            child.view.backgroundColor = .clear
            addChild(child)
            child.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child.view)
            let height = child.view.heightAnchor.constraint(equalToConstant: 0)
            NSLayoutConstraint.activate([
                child.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                height,
            ])
            child.didMove(toParent: self)
            self.child = child
            heightConstraint = height
            // The first height, measured now: the preferred content size
            // follows on SwiftUI's next update.
            update(height: child.sizeThatFits(in: CGSize(
                width: Self.width,
                height: CGFloat.greatestFiniteMagnitude,
            )).height)
        }

        override func preferredContentSizeDidChange(forChildContentContainer container: UIContentContainer) {
            super.preferredContentSizeDidChange(forChildContentContainer: container)
            guard container === child else { return }
            update(height: container.preferredContentSize.height)
        }

        override func viewSafeAreaInsetsDidChange() {
            super.viewSafeAreaInsetsDidChange()
            onSizeChange?()
        }

        private func update(height: CGFloat) {
            let height = height.rounded(.up)
            guard height > 0, height != paneHeight else { return }
            paneHeight = height
            heightConstraint?.constant = height
            onSizeChange?()
        }
    }

    private final class SettingsHostWindow: UIWindow {
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            switch action {
            case #selector(closeTab(_:)), #selector(closeWindow(_:)):
                true
            default:
                super.canPerformAction(action, withSender: sender)
            }
        }

        override func validate(_ command: UICommand) {
            super.validate(command)
            if command.action == #selector(closeTab(_:)) {
                command.title = NSLocalizedString("Close Window", comment: "Menu item: closes the window")
            }
        }

        @objc func closeTab(_: Any?) {
            closeWindow(nil)
        }

        @objc func closeWindow(_: Any?) {
            guard let session = windowScene?.session else { return }
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
        }
    }

#endif
