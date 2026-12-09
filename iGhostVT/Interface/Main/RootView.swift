//
//  RootView.swift
//  iGhostVT
//

import GhosttyTerminal
import SwiftUI

/// The window's whole interface. The `TabManager` is owned by the scene
/// delegate; this view (and everything under it) only borrows it, so each
/// window carries independent tabs.
struct RootView: View {
    @ObservedObject var tabManager: TabManager
    /// The presentations the window's menu commands can open.
    @ObservedObject var interface: WindowInterfaceState
    @ObservedObject private var theme = AppTheme.shared
    @ObservedObject private var agent = MacLaunchAgent.shared
    @StateObject private var keyboard = KeyboardState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focusedTabID: UUID?
    /// Snapshot of the software keyboard as the tab switcher opened. The
    /// cover resigns the terminal, so `keyboard.isVisible` is already false
    /// by the time a card is picked; without this, leaving the overview
    /// would always look like "keyboard was down".
    @State private var keyboardVisibleBeforeSwitcher = false

    /// See `SidebarVisibility`; a UserDefaults value so View ▸ Show Sidebar
    /// can flip it from UIKit.
    @AppStorage(SidebarVisibility.key) private var showsSidebar = true

    /// User-dragged sidebar width, remembered like the visibility. The
    /// resize handle clamps it, so a stored value is always presentable.
    @AppStorage("Sidebar.width") private var sidebarWidth = 300.0
    /// The strip an iPadOS window's own controls take at its top edge
    /// (`WindowControlsInsetReader`); zero everywhere else.
    @State private var windowControls = WindowControlsInset()
    /// Where the bottom content ends, and the bottom safe area an open
    /// iPhone Duo held sideways keeps with no Home indicator in it
    /// (`BottomEdgeInset`).
    @State private var bottomEdge = BottomEdgeInset()
    @State private var window: UIWindow?
    @Environment(\.layoutDirection) private var layoutDirection
    /// Whether this window shows the regular presentation — sidebar, top
    /// strip — as opposed to the phone's bottom bar. Hard-true on the Mac:
    /// a narrow Catalyst window reports a compact width class, and the
    /// phone layout there meant no top bar at all, the prompt under the
    /// traffic lights, and a pill bar at the window's foot.
    private var isRegularWidth: Bool {
        #if targetEnvironment(macCatalyst)
            true
        #else
            horizontalSizeClass == .regular
        #endif
    }

    var body: some View {
        ZStack {
            // The theme's background under everything: this is what the
            // sidebar shows, the same colour as the terminal beside it (the
            // sidebar paints nothing of its own, on the Mac or the iPad).
            theme.background(for: colorScheme)
                .opacity(WindowTranslucency.opacity)
                .ignoresSafeArea()
                .background(WindowControlsInsetReader(inset: $windowControls).ignoresSafeArea())
                .background(BottomEdgeInsetReader(inset: $bottomEdge).ignoresSafeArea())
                .background(WindowReader(window: $window))

            HStack(spacing: 0) {
                if isRegularWidth, showsSidebar {
                    SidebarView(
                        tabManager: tabManager,
                        showsSidebar: $showsSidebar,
                        bottomGap: bottomEdge.contentGap,
                        onShowSettings: { interface.showsSettingsSheet = true },
                    )
                    .frame(width: sidebarWidth)
                    .overlay(alignment: .trailing) {
                        SidebarResizeHandle(width: $sidebarWidth)
                    }
                    // The keyboard is the terminal's: the sidebar keeps its
                    // full height, settings button at the bottom, under it.
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    // Down to the bottom edge where the bottom safe area
                    // goes unused: the gear then sits as far above it as
                    // the title sits below the top.
                    .ignoresSafeArea(.container, edges: bottomEdge.unusedSafeArea > 0 ? .bottom : [])
                    // Out past the safe area as well: `move` slides it by its
                    // own width from where it stands, the safe area's edge,
                    // and on a landscape iPhone its last stretch then sat in
                    // the notch's inset until the spring settled.
                    .transition(
                        .move(edge: .leading)
                            .combined(with: .offset(
                                x: layoutDirection == .rightToLeft ? windowControls.safeAreaLeading : -windowControls.safeAreaLeading,
                            )),
                    )
                }
                terminalColumn
            }
            // The animation must hang off the container, keyed on the value:
            // `showsSidebar` is `@AppStorage`, and a UserDefaults-backed write
            // does not reliably land inside a `withAnimation` transaction, so
            // wrapping the setter leaves the transition unanimated.
            .animation(DS.Motion.smooth, value: showsSidebar)
            // A windowed iPad's red, yellow and green buttons, which the
            // safe area does not keep clear: the phone layout starts under
            // them; the sidebar layout's top row moves past them instead.
            .padding(.top, isRegularWidth ? 0 : windowControls.top)
            .environment(\.windowControlsLeading, isRegularWidth ? windowControls.leading : 0)
            // The title bar is hidden and its strip is ours: the top bar
            // rides the window's edge, the sidebar clears the traffic lights
            // itself.
            .catalystIgnoresTitleBar()
        }
        .onAppear(perform: refocus)
        .onChange(of: window) { keyboard.window = $0 }
        .onChange(of: tabManager.activeTabID) { _ in
            refocusAfterTabSwitch(softwareKeyboardWasVisible: keyboardVisibleForTabSwitch)
        }
        // Backgrounding resigns the surface's first responder (which clears
        // the FocusState through the bridge), so coming back needs the focus
        // handed out again — typing should work the moment the app does.
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            refocus()
        }
        // The Mac's windows: only the key one's terminal may take the
        // keyboard, so a window gets it as it comes to the front.
        .onReceive(interface.didBecomeKey) { refocus() }
        .onAppear {
            interface.focusActiveTerminal = focusActiveTerminalForKeyPress
            // The overview is a panel this view does not present: it takes
            // the pictures and the keyboard on its way in, and gives the
            // keyboard back on its way out (`WindowInterfaceState`).
            interface.willShowSwitcher = {
                keyboardVisibleBeforeSwitcher = keyboard.isVisible
                tabManager.capturePreviews()
            }
            interface.didHideSwitcher = {
                refocusAfterTabSwitch(
                    softwareKeyboardWasVisible: keyboardVisibleBeforeSwitcher,
                )
            }
        }
        .onChange(of: agent.status) { _ in refocus() }
        .onChange(of: tabManager.closeRequest != nil) { _ in refocus() }
        .onChange(of: tabManager.clipboardRequests.isEmpty) { _ in refocus() }
        .onChange(of: theme.selection) { _ in
            for tab in tabManager.backingTabs {
                tab.terminal.controller.setTheme(
                    GhosttyAppConfiguration.theme(custom: tab.customConfiguration),
                )
            }
        }
        .onReceive(KeyboardBarStore.shared.$entries) { _ in
            for tab in tabManager.backingTabs {
                KeyboardBarStore.shared.apply(to: tab.terminal)
            }
        }
        .settingsPresentation(isPresented: $interface.showsSettingsSheet, onDismiss: refocus)
        // One copy for the whole window: each confirmation presents as an
        // `AlertViewController` on the front-most context, so it lands above
        // the switcher's panel too.
        .closeTabConfirmation(tabManager)
        .clipboardConfirmation(tabManager)
        .relocationPrompt(MacLaunchAgent.shared)
        .updatePrompt(UpdateNotice.shared)
    }

    private var terminalColumn: some View {
        panes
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
                        showsSidebar: $showsSidebar,
                    )
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !isRegularWidth {
                    bottomInset
                }
            }
            .padding(.bottom, isRegularWidth && keyboard.isUndocked ? keyboard.overlap : 0)
            // Past an unused bottom safe area, to
            // `BottomEdgeInset.terminalMargin` above the edge. Only
            // while no keyboard is up: the keys, the accessory bar and the
            // undocked overlap above are all measured against the safe area.
            .padding(.bottom, trimsBottomSafeArea ? BottomEdgeInset.terminalMargin : 0)
            .ignoresSafeArea(.container, edges: trimsBottomSafeArea ? .bottom : [])
            // The phone keeps the terminal above the keyboard itself, in
            // `bottomInset`, and so does regular width under a floating or
            // split keyboard, in the padding: SwiftUI's own avoidance stacked
            // the keyboard on top of the bar's inset, and takes a floating
            // keyboard's height off the bottom. A docked keyboard at regular
            // width is still SwiftUI's (`KeyboardState.isUndocked`).
            .ignoresSafeArea(.keyboard, edges: isRegularWidth && !keyboard.isUndocked ? [] : .bottom)
            .catalystColumnBackground(WindowTranslucency.isEnabled ? .clear : theme.background(for: colorScheme))
    }

    /// Whether the terminal column runs past the unused bottom safe area:
    /// the sidebar layout, with no keyboard and no accessory bar up.
    private var trimsBottomSafeArea: Bool {
        isRegularWidth && bottomEdge.unusedSafeArea > 0 && !keyboard.isVisible && keyboard.overlap == 0
    }

    /// `BottomEdgeInset.contentGap` while no keyboard and no accessory bar
    /// is up; nil under them, whose layout is the safe area's as before.
    private var contentGap: CGFloat? {
        keyboard.isVisible || keyboard.overlap > 0 ? nil : bottomEdge.contentGap
    }

    /// How far above the column's bottom the terminal's last row ends: the
    /// gap in the sidebar layout; on the phone the bar below keeps it.
    private var terminalBottomGap: CGFloat? {
        isRegularWidth ? contentGap : nil
    }

    private var bottomInset: some View {
        ZStack(alignment: .bottom) {
            toolbarInset
                .modifier(HiddenWhileFinding(search: tabManager.activeTab?.search))
            if let tab = tabManager.activeTab {
                FindDock(search: tab.search, placement: .inset(keyboardOverlap: keyboard.overlap))
                    .id(tab.id)
            }
        }
    }

    /// What the phone keeps below the terminal: the bar, and the keyboard.
    /// The bar stays up with no tabs: `+` and settings. With a tab it is
    /// the title, the ⋯ menu, and the switcher.
    ///
    /// Under the software keyboard the inset is the taller of the two, not
    /// their sum, and the bar stays where it is: the keys rise over it and
    /// it fades out beneath them, while the terminal's bottom edge follows
    /// the keyboard alone. With only the accessory bar up (a hardware
    /// keyboard) the bar sits on top of it, as before.
    private var toolbarInset: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                Color.clear
                    .frame(height: keyboard.showsAccessoryBarOnly ? 0 : keyboard.overlap)
                BottomBar(
                    tabManager: tabManager,
                    onShowSettings: { interface.showsSettingsSheet = true },
                    onShowSwitcher: { interface.openSwitcher() },
                    // On an accessory bar it keeps 4 pt above it; with
                    // nothing under it, it ends 8 pt above the Home
                    // indicator, in the safe area, and the terminal above
                    // it gets the difference.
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

    /// Every tab's surface stays mounted so background sessions keep their
    /// grid and connection; only the active one is visible and hit-testable.
    /// Insertions and removals ride the `TabManager.tabTransition` animation;
    /// switching tabs stays an instant opacity flip.
    private var panes: some View {
        ZStack {
            if tabManager.tabs.isEmpty {
                EmptyTabsView()
                    .transition(.opacity)
            }
            ForEach(tabManager.backingTabs) { tab in
                let visibleTab = tabManager.activeTab
                let isActive = tab === visibleTab?.backingTab
                TerminalPane(
                    tab: tab,
                    lockAttributes: isActive ? (visibleTab?.lockAttributes ?? tab.lockAttributes) : tab.lockAttributes,
                    isActive: isActive,
                    focusedTabID: $focusedTabID,
                    isAwaitingClose: tabManager.closeRequest === tab,
                    onCloseTab: { tabManager.requestClose(tab, from: .statusCard) },
                    onLockChange: refocus,
                    onStatusChange: refocusForStatus,
                    onFindDismiss: refocusAfterFind,
                    bottomGap: terminalBottomGap,
                )
                .transition(.asymmetric(
                    insertion: .opacity,
                    removal: .scale(scale: 0.92).combined(with: .opacity),
                ))
            }
        }
    }

    /// Whether the software keyboard was up as this tab switch began. The
    /// switcher's cover has already dismissed it, so that path uses the
    /// snapshot taken when the cover opened.
    private var keyboardVisibleForTabSwitch: Bool {
        interface.showsSwitcher ? keyboardVisibleBeforeSwitcher : keyboard.isVisible
    }

    /// Tab switch on iOS: raise the software keyboard only when it was
    /// already up. `requestFocus` is `becomeFirstResponder`, which pops it;
    /// the previous surface already resigned when the user tapped it away.
    /// A tap on the new terminal still toggles it. Catalyst always hands
    /// focus over — there is no software keyboard.
    private func refocusAfterTabSwitch(softwareKeyboardWasVisible: Bool) {
        guard !isCoveredByPresentation else { return }
        #if targetEnvironment(macCatalyst)
            refocus()
        #else
            guard let tab = tabManager.activeTab, !tab.isLocked else {
                focusedTabID = nil
                resignInactiveTerminals()
                return
            }
            if softwareKeyboardWasVisible || tab.isKeyboardLocked {
                refocus()
                return
            }
            focusedTabID = nil
            resignInactiveTerminals()
        #endif
    }

    /// A hidden tab that still holds first responder (keyboard lock, or a
    /// hardware accessory that is not a software keyboard) would eat keys
    /// after a switch that did not acquire the new surface.
    private func resignInactiveTerminals() {
        let active = tabManager.activeTab?.backingTab
        for tab in tabManager.backingTabs where tab !== active {
            guard let view = tab.terminal.attachedPlatformView, view.isFirstResponder else {
                continue
            }
            _ = view.resignFirstResponder()
        }
    }

    /// The active tab's session changed state. Into `.failed`, focus is
    /// given up outright (`refocus` sees `isCoveredByStatusAlert`) so the
    /// card can own first responder. Every other change is treated like a
    /// tab switch: a new tab's `.connecting` and `.connected` arrive right
    /// after the switch decided against the software keyboard, and a plain
    /// `refocus()` there was `becomeFirstResponder` raising it uninvited.
    private func refocusForStatus(_ status: TerminalSessionStore.Status) {
        if case .failed = status {
            refocus()
        } else {
            refocusAfterTabSwitch(softwareKeyboardWasVisible: keyboard.isVisible)
        }
    }

    /// The settings sheet or the switcher is up, and focus is theirs: a
    /// remote tab reconnecting behind the sheet changes its status, and
    /// handing the terminal first responder then took the keyboard away
    /// from the field being typed in — a device name could not be edited.
    /// Each presentation hands focus back as it is dismissed.
    private var isCoveredByPresentation: Bool {
        interface.showsSettingsSheet || interface.isSwitcherShowing
    }

    private var focusableActiveTab: TerminalTab? {
        // A locked tab must not hold keyboard focus: its surface ignores
        // touches, and hardware keys reaching it anyway would defeat the
        // lock. An overlay or modal alert owns first responder instead;
        // handing it to the terminal would leave the accessory bar up
        // under the card.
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

    /// A typed key arrived with no terminal focused (`TerminalWindow`): the
    /// active one takes it now, under `refocus`'s conditions, and
    /// synchronously — `requestFocus` hops the run loop and the key would
    /// arrive before it.
    private func focusActiveTerminalForKeyPress() -> UIResponder? {
        guard let tab = focusableActiveTab else { return nil }
        #if canImport(TmuxControl)
            if tab.store.tmux.isPresented {
                focusedTabID = nil
                guard let view = tab.store.tmux.focusedTerminal?.attachedPlatformView,
                      view.isFirstResponder || view.becomeFirstResponder()
                else { return nil }
                return view
            }
        #endif
        guard let view = tab.terminal.attachedPlatformView else { return nil }
        focusedTabID = tab.id
        guard view.isFirstResponder || view.becomeFirstResponder() else { return nil }
        return view
    }

    private func refocusAfterFind(_ terminalTakesFocus: Bool) {
        if terminalTakesFocus {
            refocus()
        }
    }

    private func refocus() {
        guard !isCoveredByPresentation else { return }
        guard let tab = focusableActiveTab else {
            focusedTabID = nil
            return
        }
        #if canImport(TmuxControl)
            if tab.store.tmux.isPresented {
                focusedTabID = nil
                tab.store.tmux.focusedTerminal?.requestFocus()
                return
            }
        #endif
        focusedTabID = tab.id
        // FocusState alone is best-effort — SwiftUI can reset it to nil
        // before the bridge acts, leaving the previous tab's surface holding
        // first responder and eating every hardware key. Hand focus over
        // imperatively so a tab switch always lands on the active terminal.
        tab.terminal.requestFocus()
    }
}

/// One tab's surface with its per-tab chrome. A separate view so the lock
/// state is actually observed: the `ForEach` in `RootView` does not watch
/// individual tabs, and a lock toggled from a context menu would otherwise
/// change nothing until an unrelated redraw. It observes the tab's
/// attributes, not the tab, which republishes on every retitle and would
/// re-evaluate the surface's whole chrome with it.
private struct TerminalPane: View {
    let tab: TerminalTab
    @ObservedObject var lockAttributes: TabAttributes
    let isActive: Bool
    let focusedTabID: FocusState<UUID?>.Binding
    /// The close alert for this tab is up; its status card steps aside.
    let isAwaitingClose: Bool
    let onCloseTab: () -> Void
    let onLockChange: () -> Void
    let onStatusChange: (TerminalSessionStore.Status) -> Void
    let onFindDismiss: (Bool) -> Void
    /// How far above the pane's bottom the last row ends, the grid's
    /// leftover above its first row (`BottomEdgeInset.gridInsets`); nil
    /// for Ghostty's own layout.
    let bottomGap: CGFloat?

    /// The surface's cell height in pixels, as it last reported it; zero
    /// before it has.
    @State private var cellHeightPixels: UInt32 = 0
    @Environment(\.displayScale) private var displayScale

    /// The lock the caption is naming right now; nil once it has faded.
    @State private var announcedLock: TabLock?
    /// Bumped per announcement, so only the newest one's timer clears it.
    @State private var announcement = 0

    var body: some View {
        content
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
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(lock.badgeTitle)
                    .transition(.opacity)
                }
            }
            .opacity(isActive ? 1 : 0)
            // The lock itself is not modeled here: `LockableTerminalView`
            // refuses hit testing and first responder at the view, so every
            // input path closes in one place while output keeps rendering.
            .allowsHitTesting(isActive)
            .accessibilityHidden(!isActive)
            .onChange(of: lockAttributes.lock) { lock in
                if isActive {
                    announce(lock)
                    onLockChange()
                }
            }
            .onAppear { if isActive { announce(lockAttributes.lock) } }
            .onChange(of: isActive) { announce($0 ? lockAttributes.lock : nil) }
            .onChange(of: ObjectIdentifier(lockAttributes)) { _ in
                if isActive { announce(lockAttributes.lock) }
            }
            // A touch the lock swallowed says why it did nothing.
            .onReceive(tab.lockedTouches) {
                if isActive, let lock = lockAttributes.lock {
                    announce(lock)
                }
            }
            // The active pane's only: a background tab's shell exiting
            // would otherwise hand the front tab's terminal first responder
            // — and the software keyboard with it — for nothing the user did.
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

    @ViewBuilder private var content: some View {
        #if canImport(TmuxControl)
            TmuxPresentation(tab: tab, workspace: tab.store.tmux, isActive: isActive, shell: surface)
        #else
            surface
        #endif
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
    }

    /// The surface, placed so its last row ends `bottomGap` above the
    /// pane's bottom.
    private var placedSurface: some View {
        GeometryReader { proxy in
            let insets = gridInsets(height: proxy.size.height)
            TerminalSurfaceView(context: tab.terminal)
                .terminalFocused(focusedTabID, equals: tab.id)
                .padding(.top, insets.top)
                .padding(.bottom, insets.bottom)
        }
        // Read off the report rather than by observing the terminal, which
        // republishes on every retitle (see the type's note).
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

    /// Shows the caption for a newly set lock and fades it after a moment;
    /// an unlock takes it down at once.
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

    /// The Mac paints the theme under the terminal column only — the
    /// sidebar beside it shows the window's blur.
    @ViewBuilder
    func catalystColumnBackground(_ color: Color) -> some View {
        #if targetEnvironment(macCatalyst)
            background(color.ignoresSafeArea())
        #else
            self
        #endif
    }
}

#if canImport(TmuxControl)
    private struct TmuxPresentation<Shell: View>: View {
        let tab: TerminalTab
        @ObservedObject var workspace: TmuxWorkspace
        let isActive: Bool
        let shell: Shell

        var body: some View {
            shell
                .allowsHitTesting(!workspace.isPresented)
                .accessibilityHidden(workspace.isPresented)
                .overlay {
                    if workspace.isPresented {
                        TmuxWorkspaceView(
                            workspace: workspace,
                            hostTerminal: tab.terminal,
                            customConfiguration: tab.customConfiguration,
                            isActive: isActive,
                        )
                    }
                }
                .onChange(of: workspace.isPresented) { showing in
                    if showing {
                        tab.search.dismiss()
                        tab.terminal.attachedPlatformView?.resignFirstResponder()
                    } else {
                        tab.search.useTerminal(tab.terminal)
                    }
                }
                .onChange(of: workspace.selectedWindowID) { _ in
                    tab.search.dismissIfTargetChanged(to: workspace.focusedTerminal)
                }
                .alert("tmux Control Mode Failed", isPresented: Binding(
                    get: { isActive && workspace.failureNotice != nil },
                    set: { if !$0 { workspace.dismissFailureNotice() } },
                )) {
                    Button("OK", role: .cancel) { workspace.dismissFailureNotice() }
                } message: {
                    Text(verbatim: workspace.failureNotice ?? "")
                }
        }
    }
#endif
