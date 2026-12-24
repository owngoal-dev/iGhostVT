//
//  RootView.swift
//  iGhostVT
//

import GhosttyTerminal
import SwiftUI

struct RootView: View {
    @ObservedObject var tabManager: TabManager
    @ObservedObject var interface: WindowInterfaceState
    @ObservedObject private var theme = AppTheme.shared
    @ObservedObject private var agent = MacLaunchAgent.shared
    @StateObject private var keyboard = KeyboardState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focusedTabID: UUID?
    @State private var windowControls = WindowControlsInset()
    @State private var bottomEdge = BottomEdgeInset()
    @State private var window: UIWindow?
    @Environment(\.layoutDirection) private var layoutDirection

    private var isRegularWidth: Bool {
        horizontalSizeClass.usesRegularChrome
    }

    var body: some View {
        ZStack {
            theme.background(for: colorScheme)
                .opacity(WindowTranslucency.opacity)
                .ignoresSafeArea()
                .background(WindowControlsInsetReader(inset: $windowControls).ignoresSafeArea())
                .background(BottomEdgeInsetReader(inset: $bottomEdge).ignoresSafeArea())
                .background(WindowReader(window: $window))

            HStack(spacing: 0) {
                if isRegularWidth, interface.showsSidebar {
                    SidebarView(
                        tabManager: tabManager,
                        interface: interface,
                        bottomGap: bottomEdge.contentGap,
                        keyboardCover: keyboard.overlap > 0 ? keyboard.overlap + bottomEdge.unusedSafeArea : 0,
                        onShowSettings: { interface.showsSettingsSheet = true },
                    )
                    .frame(width: interface.sidebarWidth)
                    .overlay(alignment: .trailing) {
                        SidebarResizeHandle(width: $interface.sidebarWidth)
                    }
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .ignoresSafeArea(.container, edges: bottomEdge.unusedSafeArea > 0 ? .bottom : [])
                    // Offset past the leading safe area so the slide clears a landscape notch.
                    .transition(
                        .move(edge: .leading)
                            .combined(with: .offset(
                                x: layoutDirection == .rightToLeft
                                    ? windowControls.safeAreaLeading
                                    : -windowControls.safeAreaLeading,
                            )),
                    )
                }
                terminalColumn
            }
            .animation(DS.Motion.smooth, value: interface.showsSidebar)
            .padding(.top, isRegularWidth ? 0 : windowControls.top)
            .environment(\.windowControlsLeading, isRegularWidth ? windowControls.leading : 0)
            .catalystIgnoresTitleBar()
        }
        .acceptsTabsFromOtherWindows(tabManager)
        .onAppear {
            interface.focusActiveTerminal = focusActiveTerminalForKeyPress
            interface.willShowSwitcher = {
                interface.keyboardVisibleBeforeSwitcher = keyboard.isVisible
                tabManager.capturePreviews()
            }
            interface.didHideSwitcher = {
                refocusAfterTabSwitch(softwareKeyboardWasVisible: interface.keyboardVisibleBeforeSwitcher)
            }
            refocus()
        }
        .onChange(of: window) { keyboard.window = $0 }
        .onChange(of: tabManager.activeTabID) { _ in
            refocusAfterTabSwitch(softwareKeyboardWasVisible: keyboardVisibleForTabSwitch)
        }
        // Backgrounding resigns first responder; re-acquire focus on return.
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            refocus()
        }
        .onReceive(interface.didBecomeKey) { refocus() }
        .onChange(of: agent.status) { _ in refocus() }
        .onChange(of: tabManager.closeRequest != nil) { _ in refocus() }
        .onChange(of: tabManager.clipboardRequests.isEmpty) { _ in refocus() }
        .onChange(of: theme.selection) { _ in
            for tab in tabManager.tabs {
                tab.terminal.controller.setTheme(
                    GhosttyAppConfiguration.theme(custom: tab.customConfiguration),
                )
            }
        }
        // Published on willSet: apply what was sent, not what the store still holds.
        .onReceive(KeyboardBarStore.shared.$entries) { entries in
            for tab in tabManager.tabs {
                KeyboardBarStore.apply(entries, to: tab.terminal)
            }
        }
        .settingsPresentation(isPresented: $interface.showsSettingsSheet, onDismiss: refocus)
        .closeTabConfirmation(tabManager)
        .clipboardConfirmation(tabManager)
        .relocationPrompt(MacLaunchAgent.shared)
        .updatePrompt(UpdateNotice.shared)
    }

    private var terminalColumn: some View {
        panes
            // The keyboard reports its final frame up front: resize the grid once, not at every height of the slide.
            .animation(nil, value: keyboard.overlap)
            // UIKit moves a docked keyboard; animating the bottom gap away as well would resize the grid twice.
            .animation(nil, value: isRegularWidth && keyboard.isVisible)
            .overlay {
                if isRegularWidth, let tab = tabManager.activeTab {
                    GeometryReader { proxy in
                        FindDock(search: tab.search, placement: .floating(columnWidth: proxy.size.width))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                    .id(tab.id)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if isRegularWidth {
                    TabStripBar(
                        tabManager: tabManager,
                        showsSidebar: $interface.showsSidebar,
                    )
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !isRegularWidth {
                    bottomInset
                }
            }
            .padding(.bottom, isRegularWidth && keyboard.isUndocked ? keyboard.overlap : 0)
            .padding(.bottom, trimsBottomSafeArea ? BottomEdgeInset.terminalMargin : 0)
            .ignoresSafeArea(.container, edges: trimsBottomSafeArea ? .bottom : [])
            // Compact and undocked-keyboard regular layouts avoid the keyboard manually; docked regular uses SwiftUI's avoidance.
            .ignoresSafeArea(.keyboard, edges: isRegularWidth && !keyboard.isUndocked ? [] : .bottom)
            .modifier(MissedAccessoryBarPadding(coveredHeight: dockedKeyboardHeight))
            .catalystColumnBackground(WindowTranslucency.isEnabled ? .clear : theme.background(for: colorScheme))
    }

    /// How much of the window a docked software keyboard covers at regular width, down to the window's bottom edge.
    private var dockedKeyboardHeight: CGFloat {
        guard isRegularWidth, keyboard.isVisible, let window else { return 0 }
        return keyboard.overlap + window.safeAreaInsets.bottom
    }

    private var trimsBottomSafeArea: Bool {
        isRegularWidth && bottomEdge.unusedSafeArea > 0 && !keyboard.isVisible && keyboard.overlap == 0
    }

    private var terminalBottomGap: CGFloat? {
        isRegularWidth && !keyboard.isVisible && keyboard.overlap == 0 ? bottomEdge.contentGap : nil
    }

    private var bottomInset: some View {
        ZStack(alignment: .bottom) {
            toolbarInset
                .modifier(HiddenWhileFinding(search: tabManager.activeTab?.search))
            if let tab = tabManager.activeTab {
                FindDock(
                    search: tab.search,
                    placement: .inset(
                        keyboardOverlap: keyboard.overlap,
                        isKeyBarOnly: keyboard.showsAccessoryBarOnly,
                    ),
                )
                .id(tab.id)
            }
        }
    }

    /// Software keyboard overlaps and hides the bottom bar; a hardware accessory bar lifts it above the overlap.
    private var toolbarInset: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                Color.clear
                    .frame(height: keyboard.showsAccessoryBarOnly ? 0 : keyboard.overlap)
                BottomBar(
                    tabManager: tabManager,
                    onShowSettings: { interface.showsSettingsSheet = true },
                    onShowSwitcher: { interface.openSwitcher() },
                    endsAboveHomeIndicator: !keyboard.showsAccessoryBarOnly,
                )
                .opacity(keyboard.isVisible ? 0 : 1)
                .allowsHitTesting(!keyboard.isVisible)
                .accessibilityHidden(keyboard.isVisible)
            }
            Color.clear
                .frame(height: keyboard.showsAccessoryBarOnly ? keyboard.overlap : 0)
        }
    }

    /// Keep every tab's surface mounted so background sessions preserve their grid; toggle visibility only.
    private var panes: some View {
        ZStack {
            if tabManager.tabs.isEmpty {
                EmptyTabsView()
                    .transition(.opacity)
            }
            ForEach(tabManager.tabs) { tab in
                TerminalPane(
                    tab: tab,
                    attributes: tab.attributes,
                    isActive: tab.id == tabManager.activeTabID,
                    focusedTabID: $focusedTabID,
                    isAwaitingClose: tabManager.closeRequest === tab,
                    onCloseTab: { tabManager.requestClose(tab, from: .statusCard) },
                    onLockChange: refocus,
                    onStatusChange: refocusForStatus,
                    onFindDismiss: { if $0 { refocus() } },
                    bottomGap: terminalBottomGap,
                )
                .transition(.asymmetric(
                    insertion: .opacity,
                    removal: .scale(scale: 0.92).combined(with: .opacity),
                ))
            }
        }
    }

    private var keyboardVisibleForTabSwitch: Bool {
        interface.showsSwitcher ? interface.keyboardVisibleBeforeSwitcher : keyboard.isVisible
    }

    /// On iOS, raise the software keyboard on tab switch only if it was already up (or keyboard-locked); Catalyst always focuses.
    private func refocusAfterTabSwitch(softwareKeyboardWasVisible: Bool) {
        guard !isCoveredByPresentation else { return }
        #if targetEnvironment(macCatalyst)
            refocus()
        #else
            if let tab = tabManager.activeTab, !tab.isLocked,
               softwareKeyboardWasVisible || tab.isKeyboardLocked
            {
                refocus()
            } else {
                focusedTabID = nil
                resignInactiveTerminals()
            }
        #endif
    }

    /// Prevent hidden tabs from still eating hardware keys after a switch that didn't focus the new surface.
    private func resignInactiveTerminals() {
        let active = tabManager.activeTabID
        for tab in tabManager.tabs where tab.id != active {
            guard let view = tab.terminal.attachedPlatformView, view.isFirstResponder else {
                continue
            }
            _ = view.resignFirstResponder()
        }
    }

    /// Drop focus on `.failed` so the error card can claim it; other status transitions avoid popping the software keyboard uninvited.
    private func refocusForStatus(_ status: TerminalSessionStore.Status) {
        if case .failed = status {
            refocus()
        } else {
            refocusAfterTabSwitch(softwareKeyboardWasVisible: keyboard.isVisible)
        }
    }

    /// Don't steal keyboard focus from Settings or the switcher when background status changes arrive.
    private var isCoveredByPresentation: Bool {
        interface.showsSettingsSheet || interface.isSwitcherShowing
    }

    private var focusableActiveTab: TerminalTab? {
        guard !isCoveredByPresentation,
              let tab = tabManager.activeTab,
              !tab.isLocked,
              !tab.search.isEditing,
              tabManager.closeRequest == nil,
              tabManager.clipboardRequests.isEmpty,
              !tab.isCoveredByStatusAlert
        else { return nil }
        return tab
    }

    /// Synchronously focuses the active terminal when a key press arrives unfocused (async `requestFocus` would miss the key).
    private func focusActiveTerminalForKeyPress() -> UIResponder? {
        guard let tab = focusableActiveTab,
              let view = tab.terminal.attachedPlatformView
        else { return nil }
        focusedTabID = tab.id
        guard view.isFirstResponder || view.becomeFirstResponder() else { return nil }
        return view
    }

    private func refocus() {
        guard !isCoveredByPresentation else { return }
        guard let tab = focusableActiveTab else {
            focusedTabID = nil
            return
        }
        focusedTabID = tab.id
        // Imperatively hand over first responder because SwiftUI `FocusState` can reset before the bridge acts.
        tab.terminal.requestFocus()
    }
}

/// SwiftUI can avoid a second window's keyboard without the accessory bar that stands on it.
/// Adds only that bar, so the rest keeps the keyboard's own avoidance and animation.
private struct MissedAccessoryBarPadding: ViewModifier {
    let coveredHeight: CGFloat

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            content.padding(.bottom, missedHeight(avoided: proxy.safeAreaInsets.bottom))
        }
    }

    private func missedHeight(avoided: CGFloat) -> CGFloat {
        let missed = coveredHeight - avoided
        // Accessory bars stay well under 100 pt; a larger gap means SwiftUI heard first that the keyboard is leaving.
        return missed > 0 && missed < 100 ? missed : 0
    }
}

/// Observes `TabAttributes`, not `TerminalTab`, so context-menu lock toggles redraw immediately
/// while retitles don't re-evaluate the pane chrome.
private struct TerminalPane: View {
    let tab: TerminalTab
    @ObservedObject var attributes: TabAttributes
    let isActive: Bool
    let focusedTabID: FocusState<UUID?>.Binding
    let isAwaitingClose: Bool
    let onCloseTab: () -> Void
    let onLockChange: () -> Void
    let onStatusChange: (TerminalSessionStore.Status) -> Void
    let onFindDismiss: (Bool) -> Void
    let bottomGap: CGFloat?

    @State private var cellHeightPixels: UInt32 = 0
    @Environment(\.displayScale) private var displayScale
    @State private var announcedLock: TabLock?
    @State private var announcement = 0

    var body: some View {
        surface
            .opacity(isActive ? 1 : 0)
            .allowsHitTesting(isActive)
            .accessibilityHidden(!isActive)
            .onChange(of: attributes.lock) { lock in
                announce(lock)
                // A tab behind can be locked from the sidebar, which must not raise the front tab's keyboard.
                if isActive {
                    onLockChange()
                }
            }
            .onReceive(tab.lockedTouches) {
                if isActive, let lock = attributes.lock {
                    announce(lock)
                }
            }
            // Only forward active tab status so background exits don't steal focus or pop the keyboard.
            .onReceive(tab.store.$status) { status in
                switch status {
                case .failed, .elsewhere: tab.search.dismiss()
                case .idle, .connecting, .connected: break
                }
                if isActive {
                    onStatusChange(status)
                }
            }
            .onAppear { tab.search.setSurfaceActive(isActive) }
            .onChange(of: isActive) { tab.search.setSurfaceActive($0) }
            .onReceive(tab.search.dismissals) { terminalTakesFocus in
                if isActive {
                    onFindDismiss(terminalTakesFocus)
                }
            }
    }

    private var surface: some View {
        placedSurface
            .overlay {
                SessionStatusOverlay(
                    store: tab.store,
                    isActive: isActive,
                    isAwaitingClose: isAwaitingClose,
                    onCloseTab: onCloseTab,
                )
            }
            .overlay(alignment: .topTrailing) {
                if let lock = announcedLock {
                    HStack(spacing: DS.Padding.xs) {
                        TabLockBadge(lock: lock, font: DS.Font.caption)
                        Text(lock.badgeTitle)
                            .font(DS.Font.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, DS.Padding.m)
                    .padding(.vertical, DS.Padding.xs)
                    .background(.thinMaterial, in: Capsule())
                    .padding(DS.Padding.m)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(lock.badgeTitle)
                    .transition(.opacity)
                }
            }
    }

    private var placedSurface: some View {
        GeometryReader { proxy in
            let insets = gridInsets(height: proxy.size.height)
            TerminalSurfaceView(context: tab.terminal)
                .terminalFocused(focusedTabID, equals: tab.id)
                .padding(.top, insets.top)
                .padding(.bottom, insets.bottom)
        }
        // Reads `$surfaceSize` directly rather than observing the terminal to avoid re-renders on retitle.
        .onReceive(tab.terminal.$surfaceSize) { size in
            let pixels = size?.cellHeightPixels ?? 0
            if pixels != cellHeightPixels {
                cellHeightPixels = pixels
            }
        }
    }

    private func gridInsets(height: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
        guard let bottomGap else { return (0, 0) }
        return BottomEdgeInset.gridInsets(
            height: height,
            gap: bottomGap,
            cellHeightPixels: cellHeightPixels,
            scale: displayScale,
            customConfiguration: tab.customConfiguration,
        )
    }

    private func announce(_ lock: TabLock?) {
        announcement += 1
        let current = announcement
        withAnimation(DS.Motion.smooth) { announcedLock = lock }
        guard lock != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard announcement == current else { return }
            withAnimation(DS.Motion.smooth) { announcedLock = nil }
        }
    }
}

private extension View {
    @ViewBuilder
    func catalystIgnoresTitleBar() -> some View {
        #if targetEnvironment(macCatalyst)
            ignoresSafeArea(.container, edges: .top)
        #else
            self
        #endif
    }

    /// Catalyst paints the theme under the terminal column only so the sidebar shows window blur.
    @ViewBuilder
    func catalystColumnBackground(_ color: Color) -> some View {
        #if targetEnvironment(macCatalyst)
            background(color.ignoresSafeArea())
        #else
            self
        #endif
    }
}
