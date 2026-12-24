//
//  SettingsWindow.swift
//  iGhostVT
//

import AppKit

@MainActor
enum SettingsWindow {
    private static var controller: SettingsWindowController?

    /// Opens the window, or brings the open one forward, showing `pane` when one is named, the last one shown otherwise.
    static func open(showing pane: SettingsPane?) {
        let isNew = controller == nil
        let controller = controller ?? SettingsWindowController { self.controller = nil }
        self.controller = controller
        if let pane {
            controller.show(pane)
        }
        guard let window = controller.window else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        if isNew {
            // AppKit starts out in the first field there is, the device's name selected for the next key to replace.
            window.makeFirstResponder(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    static func isSettings(_ window: NSWindow) -> Bool {
        window === controller?.window
    }
}

/// The raw values are kept in `Settings.macPane`.
enum SettingsPane: String, CaseIterable {
    case general, appearance, keyboard, remote, configuration, advanced, about

    static let width: CGFloat = 524

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .appearance: String(localized: "Appearance")
        case .keyboard: String(localized: "Keyboard")
        case .remote: String(localized: "Remote")
        case .configuration: String(localized: "Configuration")
        case .advanced: String(localized: "Advanced")
        case .about: String(localized: "About")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .keyboard: "keyboard"
        case .remote: "network"
        case .configuration: "doc.text"
        case .advanced: "gearshape.2"
        case .about: "info.circle"
        }
    }

    /// Of a pane whose content scrolls. The window fits to the others.
    var fixedHeight: CGFloat? {
        switch self {
        case .general, .appearance, .advanced, .remote: nil
        case .keyboard, .configuration, .about: 431
        }
    }

    @MainActor
    func makeController() -> NSViewController {
        switch self {
        case .general: GeneralPane()
        case .appearance: AppearancePane()
        case .keyboard: KeyboardPane()
        case .remote: RemotePane()
        case .configuration: ConfigurationPane()
        case .advanced: AdvancedPane()
        case .about: AboutPane()
        }
    }
}

private final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
    NSMenuItemValidation
{
    private static let selectedPaneKey = "Settings.macPane"

    private let container = SettingsContainer()
    private let onClose: () -> Void
    private var pane: SettingsPane?
    private var isFitPending = false

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: SettingsPane.width, height: 1),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: true,
        )
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = .fullScreenNone
        window.delegate = self
        window.contentViewController = container
        let toolbar = NSToolbar(identifier: "settings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbarStyle = .preference
        window.toolbar = toolbar
        container.onHeightChange = { [weak self] in self?.fitSoon() }

        let stored = UserDefaults.standard.string(forKey: Self.selectedPaneKey)
        show(stored.flatMap(SettingsPane.init(rawValue:)) ?? .general)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func windowWillClose(_: Notification) {
        // Before the window is gone: what a pane does as it leaves (saving a name, ending a pairing) needs no window,
        // but AppKit tells a pane about it only when its view is taken out.
        container.show(nil)
        onClose()
        // AppKit is still in the middle of closing with this as the delegate.
        DispatchQueue.main.async { withExtendedLifetime(self) {} }
    }

    // MARK: - Panes

    func show(_ pane: SettingsPane) {
        guard pane != self.pane else { return }
        self.pane = pane
        UserDefaults.standard.set(pane.rawValue, forKey: Self.selectedPaneKey)
        window?.title = pane.title
        window?.toolbar?.selectedItemIdentifier = Self.identifier(of: pane)
        container.show(pane)
        fit()
    }

    /// A turn later: the window must not be resized from within a layout pass.
    private func fitSoon() {
        guard !isFitPending else { return }
        isFitPending = true
        DispatchQueue.main.async { [weak self] in
            self?.isFitPending = false
            self?.fit()
        }
    }

    /// The top edge stays where it is.
    private func fit() {
        guard let window, let content = window.contentView else { return }
        let growth = container.paneHeight - content.frame.height
        guard abs(growth) >= 1 else { return }
        var frame = window.frame
        frame.size.height += growth
        frame.origin.y -= growth
        window.setFrame(
            frame,
            display: true,
            animate: window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        )
    }

    // MARK: - Close Tab and Close Window

    @objc func closeTab(_: Any?) {
        window?.performClose(nil)
    }

    @objc func closeWindow(_: Any?) {
        window?.performClose(nil)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(closeTab(_:)) {
            menuItem.title = NSLocalizedString("Close Window", comment: "Menu item: closes the window")
        }
        return true
    }

    // MARK: - Toolbar

    @objc private func selectPane(_ sender: NSToolbarItem) {
        guard let pane = SettingsPane(rawValue: sender.itemIdentifier.rawValue) else { return }
        show(pane)
    }

    private static func identifier(of pane: SettingsPane) -> NSToolbarItem.Identifier {
        NSToolbarItem.Identifier(pane.rawValue)
    }

    func toolbar(
        _: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar _: Bool,
    ) -> NSToolbarItem? {
        guard let pane = SettingsPane(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: nil)
        item.label = pane.title
        item.target = self
        item.action = #selector(selectPane(_:))
        return item
    }

    func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(Self.identifier(of:))
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
}

/// Holds the pane at its own height under the toolbar, whatever the window's height is at the moment.
private final class SettingsContainer: NSViewController {
    var onHeightChange: () -> Void = {}
    private var frameChanges: NSObjectProtocol?

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: SettingsPane.width, height: 1))
        view.clipsToBounds = true
    }

    func show(_ pane: SettingsPane?) {
        for child in children {
            child.presentedViewControllers?.forEach(child.dismiss)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        frameChanges.map(NotificationCenter.default.removeObserver)
        frameChanges = nil
        guard let pane else { return }
        let child = pane.makeController()
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        // Under an alert or the Copied note: neither covers the toolbar.
        view.addSubview(child.view, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.widthAnchor.constraint(equalToConstant: SettingsPane.width),
        ])
        if let height = pane.fixedHeight {
            child.view.heightAnchor.constraint(equalToConstant: height).isActive = true
        }
        view.layoutSubtreeIfNeeded()
        frameChanges = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: child.view,
            queue: nil,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onHeightChange() }
        }
    }

    var paneHeight: CGFloat {
        (children.first?.view.frame.height ?? 0).rounded(.up)
    }
}
