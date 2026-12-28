//
//  TerminalRootController.swift
//  iGhostVT
//

import Combine
import UIKit

/// A window's terminals and everything around them.
///
/// `layoutPanes()` is the only place that sizes a terminal, `removePane(_:)` the only one that takes it off the window,
/// and `FocusCoordinator` the only one that moves the keyboard. Nothing here animates a terminal's size: each step on
/// the way would be one more resize for the program running in it.
final class TerminalRootController: UIViewController {
    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let keyboard = KeyboardState()
    private let focus: FocusCoordinator
    private var prompts: WindowPrompts?

    private var panes: [TerminalTab.ID: TerminalPaneView] = [:]
    private var frontPane: TerminalPaneView?
    private let paneHost = UIView()
    private let noTabs = NoTabsView()
    private let findDock = FindDockView()
    private let bottomBar: BottomBarView
    private let topStrip: TabStripView
    /// Made when it is first shown: a phone held upright never does.
    private var sidebar: SidebarListView?
    private var divider: SidebarDivider?

    private var layout: PaneLayout?
    private var layoutInput: PaneLayout.Input?
    private var layoutCount = 0
    /// Set while the window turns, folds or is resized: size class, size and safe area do not change together.
    private var isInTransition = false

    private var sidebarState: SidebarState
    /// The width under the finger, stored only when it lifts.
    private var draggedSidebarWidth: CGFloat?
    private var isFinding = false
    private var findObservation: AnyCancellable?
    #if !targetEnvironment(macCatalyst)
        private let composerDock = ComposerDockView()
        private var isComposing = false
        private var composerObservations: Set<AnyCancellable> = []
    #endif
    private var rowCheck: DispatchWorkItem?
    private var settings: UIViewController?
    private var cancellables: Set<AnyCancellable> = []

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        sidebarState = interface.sidebar
        bottomBar = BottomBarView(tabManager: tabManager, interface: interface)
        topStrip = TabStripView(tabManager: tabManager, interface: interface)
        focus = FocusCoordinator(
            tabManager: tabManager,
            interface: interface,
            isKeyboardUp: { [keyboard] in keyboard.isUp },
            isCovered: { [weak interface] in
                interface.map { $0.showsSettingsSheet || $0.isSwitcherShowing || $0.isWelcoming } ?? true
            },
        )
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    #if !targetEnvironment(macCatalyst)
        /// Down a side, the status bar would take its column from every row of the terminal.
        @available(iOS 27.1, *)
        override var preferredVerticalBarBehavior: UIVerticalBarBehavior {
            .disabled
        }
    #endif

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        for view in [paneHost, noTabs, findDock, bottomBar, topStrip] {
            self.view.addSubview(view)
            // VoiceOver reads each part through before the next, rather than across the window line by line.
            view.shouldGroupAccessibilityChildren = true
        }
        for view in [noTabs, findDock, topStrip] {
            view.isHidden = true
        }
        findDock.alpha = 0
        #if !targetEnvironment(macCatalyst)
            view.insertSubview(composerDock, belowSubview: findDock)
            composerDock.isHidden = true
            composerDock.alpha = 0
            composerDock.shouldGroupAccessibilityChildren = true
            composerDock.keyBar = { [weak self] in self?.frontPane?.terminal.inputAccessoryView }
            composerDock.onHeightChange = { [weak self] in self?.view.setNeedsLayout() }
        #endif
        view.addInteraction(UIDropInteraction(delegate: self))
        makeDivider()
        applyTheme()
        observe()
        tabsDidChange(nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        paneHost.frame = view.bounds
        guard let window = view.window else { return }
        attach(to: window)
        layoutPanes()
    }

    /// A full-screen page takes this view off the window for a while; the window it belongs to stays the same.
    private func attach(to window: UIWindow) {
        guard keyboard.window !== window else { return }
        keyboard.window = window
        prompts = WindowPrompts(tabManager: tabManager, window: window) { [weak self] in
            self?.focus.keyboardMayReturn()
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        layOutOnce(with: coordinator)
    }

    override func willTransition(
        to newCollection: UITraitCollection,
        with coordinator: UIViewControllerTransitionCoordinator,
    ) {
        super.willTransition(to: newCollection, with: coordinator)
        layOutOnce(with: coordinator)
    }

    /// Once everything about the window has its new value, inside the transition's own animation.
    private func layOutOnce(with coordinator: UIViewControllerTransitionCoordinator) {
        guard !isInTransition else { return }
        isInTransition = true
        let settle = { [weak self] in
            guard let self, isInTransition else { return }
            view.window?.layoutIfNeeded()
            isInTransition = false
            layoutPanes()
        }
        let isAnimated = coordinator.animate(alongsideTransition: { _ in settle() }, completion: { _ in settle() })
        if !isAnimated {
            settle()
        }
    }

    /// The window moved or changed its size, which the keyboard's own notifications do not always follow.
    func windowGeometryDidChange() {
        guard !isInTransition else { return }
        keyboard.remeasure()
        view.setNeedsLayout()
    }

    // MARK: - What Happens Elsewhere

    private func observe() {
        interface.focusActiveTerminal = { [weak self] in self?.focus.focusForKeyPress() }
        interface.willShowSwitcher = { [weak self] in
            guard let self else { return }
            interface.keyboardVisibleBeforeSwitcher = focus.isKeyboardInUse
            tabManager.capturePreviews()
        }
        interface.didHideSwitcher = { [weak self] in self?.focus.overviewDidClose() }
        keyboard.onChange = { [weak self] animated in self?.layoutPanes(animated ? .keyboard : nil) }

        tabManager.didChange
            .sink { [weak self] motion in self?.tabsDidChange(motion) }
            .store(in: &cancellables)
        // Published before they are stored: all three go by the value they are sent.
        tabManager.$closeRequest
            .sink { [weak self] request in
                self?.panes.values.forEach { $0.isAwaitingClose = $0.tab === request }
            }
            .store(in: &cancellables)
        // The alert comes up a moment after the question, and what is typed until then must not reach the terminal.
        tabManager.$closeRequest.map { $0 != nil }
            .combineLatest(tabManager.$clipboardRequests.map { !$0.isEmpty }) { $0 || $1 }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] isAsking in
                guard !isAsking else {
                    self?.focus.willBeCovered()
                    return
                }
                // Its alert has not come up if the tab closed first.
                DispatchQueue.main.async { self?.alertDidDisappear() }
            }
            .store(in: &cancellables)
        interface.$sidebar
            .dropFirst()
            .sink { [weak self] state in self?.sidebarDidChange(state) }
            .store(in: &cancellables)
        interface.$showsSettingsSheet
            .removeDuplicates()
            .sink { [weak self] isShown in self?.settingsRequested(isShown) }
            .store(in: &cancellables)

        AppTheme.shared.didChange
            .sink { [weak self] in self?.applyTheme() }
            .store(in: &cancellables)
        MacLaunchAgent.shared.$status
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.focus.restore() }
            .store(in: &cancellables)

        for name in [
            UIScene.willDeactivateNotification,
            UIScene.willEnterForegroundNotification,
            UIScene.didActivateNotification,
        ] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] notification in
                    guard let self, let scene = interface.window?.windowScene,
                          notification.object as? UIScene === scene
                    else { return }
                    sceneDidChange(name)
                }
                .store(in: &cancellables)
        }
        NotificationCenter.default.publisher(for: SystemAlert.didDisappear)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.alertDidDisappear() }
            .store(in: &cancellables)
    }

    private func sceneDidChange(_ notification: Notification.Name) {
        guard notification != UIScene.willDeactivateNotification else {
            if !focus.isCovered() {
                focus.keyboardWillBeTaken()
            }
            return
        }
        // Nothing was measured or resized in the background, where the system turns the window for its snapshots.
        keyboard.remeasure()
        view.setNeedsLayout()
        if notification == UIScene.didActivateNotification {
            showWelcome()
            focus.keyboardMayReturn()
        }
    }

    private func applyTheme() {
        let background = AppTheme.shared.backgroundColor
        view.backgroundColor = background
        // It slides over the terminals.
        sidebar?.backgroundColor = background
        for view in [findDock, bottomBar, topStrip] {
            view.followThemeLook(traitCollection)
        }
        #if !targetEnvironment(macCatalyst)
            composerDock.followThemeLook(traitCollection)
        #endif
        panes.values.forEach { $0.showTheme() }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) {
            applyTheme()
        }
    }

    // MARK: - Tabs

    /// A new tab is shown first, then given the keyboard, and only then is the old one hidden or removed: the keyboard
    /// passes from one terminal to the other without going down.
    private func tabsDidChange(_ motion: TabMotion?) {
        let passesFocus = focus.passesFocusOnTabSwitch
        let spring = motion.map { $0 == .structure ? DS.Spring.structure : .smooth }
        let mounted = tabManager.tabs.filter { panes[$0.id] == nil }.map(mountPane(for:))
        let previous = frontPane
        let front = tabManager.activeTabID.flatMap { panes[$0] }
        frontPane = front
        if front !== previous {
            observeFind(in: front?.tab.search)
            #if !targetEnvironment(macCatalyst)
                observeComposer(of: front?.tab)
            #endif
            show(front, fading: mounted.contains { $0 === front } ? spring : nil)
        }
        let open = Set(tabManager.tabs.map(\.id))
        for pane in panes.values.filter({ !open.contains($0.tab.id) }) {
            removePane(pane, wasFront: pane === previous, passesFocus: passesFocus, spring)
        }
        if front !== previous {
            focus.restoreAfterTabSwitch(passesFocus: passesFocus)
            previous?.setFront(false)
        }
        showNoTabs(front == nil, spring)
        view.setNeedsLayout()
        scheduleRowCheck()
    }

    private func mountPane(for tab: TerminalTab) -> TerminalPaneView {
        let pane = TerminalPaneView(tab: tab) { [weak self, weak tab] in
            guard let self, let tab else { return }
            tabManager.requestClose(tab, from: .statusCard)
        }
        // A tab behind can be locked from the sidebar, or lose its shell, and neither may move the keyboard.
        pane.onStatusChange = { [weak self, weak pane] status in
            guard let self, let pane, pane === frontPane else { return }
            focus.statusDidChange(status)
        }
        #if !targetEnvironment(macCatalyst)
            pane.terminal.mayToggleKeyboard = { [weak self] in self?.focus.mayToggleKeyboard() ?? true }
        #endif
        pane.onLockChange = { [weak self, weak pane] in
            guard let self, let pane, pane === frontPane else { return }
            focus.restore()
        }
        pane.onFindDismiss = { [weak self, weak pane] terminalTakesFocus in
            guard let self, let pane, pane === frontPane, terminalTakesFocus else { return }
            focus.restore()
        }
        pane.onRowsChange = { [weak self] in self?.scheduleRowCheck() }
        pane.isAwaitingClose = tabManager.closeRequest === tab
        panes[tab.id] = pane
        UIView.performWithoutAnimation {
            paneHost.addSubview(pane)
            if let layout {
                pane.place(layout)
            }
        }
        return pane
    }

    /// Only a new pane fades in, and the one it replaces is gone at once: two terminals drawing at the same time hold
    /// twice the memory.
    private func show(_ pane: TerminalPaneView?, fading spring: DS.Spring?) {
        guard let pane else { return }
        pane.setFront(true)
        guard let spring, layout != nil else { return }
        pane.alpha = 0
        DS.animate(spring) { pane.alpha = 1 }
    }

    /// Every way out of the window ends here: closed, detached, or moved to another window.
    private func removePane(
        _ pane: TerminalPaneView,
        wasFront: Bool,
        passesFocus: Bool,
        _ spring: DS.Spring?,
    ) {
        // Only a picture of it leaves, taken while it is still in the window. A terminal behind draws nothing, and
        // has no picture.
        let picture = wasFront && spring != nil ? pane.terminal.picture() : nil
        let hadFocus = pane.terminal.isFirstResponder
        var isFocusPassedOn = false
        if hadFocus {
            focus.restoreAfterTabSwitch(passesFocus: passesFocus)
            isFocusPassedOn = !pane.terminal.isFirstResponder
            // Nobody took over: the keyboard and its bar go down together now, not in two parts with the view.
            if !isFocusPassedOn {
                _ = pane.terminal.resignFirstResponder()
            }
        }
        if let picture, let spring {
            animateExit(picture, from: pane.terminal.convert(pane.terminal.bounds, to: paneHost), spring)
        }
        panes[pane.tab.id] = nil
        pane.removeFromSuperview()
        // The next terminal's key bar is not in its window before this turn is over, and would be measured as gone. It
        // tells when it is there.
        if !isFocusPassedOn {
            keyboard.remeasure()
        }
        if hadFocus {
            checkKeyBar(of: pane.terminal)
        }
    }

    private func animateExit(_ picture: UIImage, from frame: CGRect, _ spring: DS.Spring) {
        let exit = UIImageView(image: picture)
        exit.frame = frame
        paneHost.addSubview(exit)
        DS.animate(spring) {
            exit.alpha = 0
            exit.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        } completion: {
            exit.removeFromSuperview()
        }
    }

    /// The system was seen to leave a removed terminal's key bar on screen. By now it had time to take it down.
    private func checkKeyBar(of terminal: LockableTerminalView) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, terminal.window == nil, terminal.inputAccessoryView?.window != nil,
                  view.window?.firstResponderView == nil
            else { return }
            AppLog.warning(.keyboard, "the key bar of a terminal that left the window is still on screen")
            terminal.reloadInputViews()
            keyboard.remeasure()
        }
    }

    private func showNoTabs(_ isShown: Bool, _ spring: DS.Spring?) {
        guard noTabs.isHidden == isShown else { return }
        guard let spring, layout != nil else {
            noTabs.isHidden = !isShown
            noTabs.alpha = isShown ? 1 : 0
            return
        }
        if isShown {
            noTabs.isHidden = false
            noTabs.alpha = 0
        }
        DS.animate(spring) {
            self.noTabs.alpha = isShown ? 1 : 0
        } completion: { [weak self] in
            guard let self else { return }
            noTabs.isHidden = !tabManager.tabs.isEmpty
        }
    }

    private func observeFind(in search: TerminalSearch?) {
        findDock.search?.isEditing = false
        findDock.search = search
        showFind(search?.isPresented == true, animated: false)
        findObservation = search?.$isPresented
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] isPresented in self?.showFind(isPresented, animated: true) }
    }

    /// Fades where it floats over the terminal. In the bottom bar's place the two change over at once.
    private func showFind(_ isShown: Bool, animated: Bool) {
        isFinding = isShown
        // Before the layout: its field asks for the keyboard in this same turn, and one size does for both.
        view.setNeedsLayout()
        if isShown {
            findDock.isHidden = false
        }
        guard animated, let layout, layout.placement != .bottomBar else {
            findDock.alpha = isShown ? 1 : 0
            findDock.isHidden = !isShown
            return
        }
        DS.animate(.snappy) {
            self.findDock.alpha = isShown ? 1 : 0
        } completion: { [weak self] in
            guard let self else { return }
            findDock.isHidden = !isFinding
        }
    }

    #if !targetEnvironment(macCatalyst)
        // MARK: - Message

        /// Find and the message field want the same place: the one opened last has it.
        private func observeComposer(of tab: TerminalTab?) {
            composerObservations = []
            composerDock.composer = tab?.composer
            showComposer(tab?.composer.isPresented == true, animated: false)
            guard let tab else { return }
            tab.composer.$isPresented
                .dropFirst()
                .removeDuplicates()
                .sink { [weak self, weak tab] isPresented in
                    if isPresented {
                        tab?.search.dismiss()
                    }
                    self?.showComposer(isPresented, animated: true)
                }
                .store(in: &composerObservations)
            tab.composer.dismissals
                .sink { [weak self] terminalTakesFocus in
                    guard terminalTakesFocus else { return }
                    self?.focus.restore()
                }
                .store(in: &composerObservations)
            tab.search.$isPresented
                .filter(\.self)
                .sink { [weak tab] _ in tab?.composer.dismiss() }
                .store(in: &composerObservations)
        }

        private func showComposer(_ isShown: Bool, animated: Bool) {
            isComposing = isShown
            view.setNeedsLayout()
            if isShown {
                composerDock.isHidden = false
            }
            guard animated, layout != nil else {
                composerDock.alpha = isShown ? 1 : 0
                composerDock.isHidden = !isShown
                return
            }
            DS.animate(.snappy) {
                self.composerDock.alpha = isShown ? 1 : 0
            } completion: { [weak self] in
                guard let self else { return }
                composerDock.isHidden = !isComposing
            }
        }

        private func composerHeight(columnWidth: CGFloat, isRegular: Bool) -> PaneLayout.ComposerHeight? {
            guard isComposing else { return nil }
            let width = PaneLayout.composerWidth(columnWidth: columnWidth, isRegular: isRegular)
            return .init(resting: composerDock.restingHeight, current: composerDock.height(width: width))
        }
    #endif

    // MARK: - Layout

    /// Reads the window in this one place, for `PaneLayout` to work everything out from.
    private func currentInput(of window: UIWindow) -> PaneLayout.Input {
        let safeArea = window.safeAreaInsets
        let controls = WindowControlInsets(of: view)
        let isRegular = traitCollection.usesRegularChrome
        let sidebarWidth = draggedSidebarWidth ?? CGFloat(sidebarState.sidebarWidth)
        var input = PaneLayout.Input(
            windowSize: window.bounds.size,
            safeTop: safeArea.top,
            safeLeft: safeArea.left,
            safeBottom: safeArea.bottom,
            safeRight: safeArea.right,
            isRegular: isRegular,
            isRightToLeft: view.effectiveUserInterfaceLayoutDirection == .rightToLeft,
            sidebarWidth: isRegular && sidebarState.showsSidebar ? sidebarWidth : nil,
            keyboard: keyboard.cover,
            isFinding: isFinding,
            statusBarCrossesTop: window.isCrossedByStatusBar,
            hasHomeIndicator: UIDevice.current.userInterfaceIdiom == .phone && safeArea.bottom > 0,
            windowControlsTop: controls.top,
            windowControlsLeading: controls.leading,
            topBar: view.topBarInsets,
        )
        #if !targetEnvironment(macCatalyst)
            let column = window.bounds.width - safeArea.left - safeArea.right - (input.sidebarWidth ?? 0)
            input.composer = composerHeight(columnWidth: column, isRegular: isRegular)
        #endif
        return input
    }

    /// Terminals take their final size at once; `spring` moves what is around them. Without one, that follows whatever
    /// animation this is called in.
    private func layoutPanes(_ spring: DS.Spring? = nil) {
        guard !isInTransition else { return }
        // Under a full-screen page this waits until the view is back in its window.
        guard let window = view.window else { return view.setNeedsLayout() }
        if layout != nil, window.windowScene?.activationState == .background {
            return
        }
        let input = currentInput(of: window)
        guard input != layoutInput else { return }
        let isFirst = layout == nil
        // The system lays the window out as the status bar takes more or less of its row, but moves nothing itself.
        var previous = layoutInput
        previous?.topBar = input.topBar
        let spring = spring ?? (previous == input ? .smooth : nil)
        let layout = PaneLayout(input)
        layoutInput = input
        layoutCount += 1
        self.layout = layout

        UIView.performWithoutAnimation {
            for pane in panes.values {
                pane.place(layout)
            }
            noTabs.frame = layout.terminalArea
            noTabs.showsCredit = input.isRegular
            noTabs.layoutIfNeeded()
            swapBars(for: layout)
            prepareSidebar(for: layout, input)
        }
        if let spring, !isFirst {
            let count = layoutCount
            DS.animate(spring) {
                self.placeChrome(layout, input)
            } completion: { [weak self] in
                // Closed, opened and closed again, the sidebar is still on its way out when the first animation ends.
                guard let self, layoutCount == count else { return }
                hideClosedSidebar()
            }
        } else {
            placeChrome(layout, input)
            hideClosedSidebar()
        }
        scheduleRowCheck()
    }

    /// The bar that comes in starts from its own place, not from wherever it was last.
    private func swapBars(for layout: PaneLayout) {
        let shown: UIView = switch layout.placement {
        case .bottomBar: bottomBar
        case .topStrip: topStrip
        }
        for bar in [bottomBar, topStrip] as [UIView] where bar.isHidden != (bar !== shown) {
            bar.isHidden = bar !== shown
            if bar === shown {
                bar.frame = layout.tabBar
            }
        }
        if !isFinding {
            findDock.frame = layout.findDock
        }
        #if !targetEnvironment(macCatalyst)
            // Comes in at its own place, whatever it had when it was last open.
            if let frame = layout.composer, composerDock.alpha == 0 || composerDock.frame.isEmpty {
                composerDock.frame = frame
                composerDock.layoutIfNeeded()
            }
        #endif
    }

    private func placeChrome(_ layout: PaneLayout, _ input: PaneLayout.Input) {
        findDock.frame = layout.findDock
        switch layout.placement {
        case .bottomBar:
            bottomBar.frame = layout.tabBar
            // In place behind the software keyboard, so that it is there when the keyboard goes.
            let isCovered = input.keyboard.isVisible || input.isFinding
            bottomBar.alpha = isCovered ? 0 : 1
            bottomBar.isUserInteractionEnabled = !isCovered
            bottomBar.accessibilityElementsHidden = isCovered
            bottomBar.layoutIfNeeded()
        case .topStrip:
            topStrip.frame = layout.tabBar
            topStrip.leadingInset = layout.sidebar == nil ? layout.leadingInset : 0
            topStrip.layoutIfNeeded()
        }
        findDock.layoutIfNeeded()
        #if !targetEnvironment(macCatalyst)
            if let frame = layout.composer {
                composerDock.frame = frame
                composerDock.layoutIfNeeded()
            }
        #endif
        placeSidebar(layout, input)
    }

    // MARK: - Sidebar

    private func sidebarDidChange(_ state: SidebarState) {
        let isToggled = state.showsSidebar != sidebarState.showsSidebar
        sidebarState = state
        layoutPanes(isToggled ? .smooth : nil)
    }

    /// Puts a sidebar about to open outside the window, past the notch of a phone on its side.
    private func prepareSidebar(for layout: PaneLayout, _ input: PaneLayout.Input) {
        guard let frame = layout.sidebar else { return }
        let sidebar = sidebar ?? makeSidebar()
        guard sidebar.isHidden else { return }
        sidebar.frame = closedSidebarFrame(width: frame.width)
        sidebar.insets = sidebarInsets(layout, input)
        sidebar.isHidden = false
        sidebar.layoutIfNeeded()
        sidebar.showActiveRow()
    }

    private func placeSidebar(_ layout: PaneLayout, _ input: PaneLayout.Input) {
        guard let sidebar, !sidebar.isHidden else { return }
        guard let frame = layout.sidebar else {
            sidebar.frame = closedSidebarFrame(width: sidebar.frame.width)
            divider?.handle.isHidden = true
            return
        }
        sidebar.frame = frame
        sidebar.insets = sidebarInsets(layout, input)
        sidebar.layoutIfNeeded()
        let line = input.isRightToLeft ? frame.minX : frame.maxX
        divider?.handle.isHidden = false
        divider?.handle.frame = CGRect(
            x: line - SidebarDivider.Handle.width / 2,
            y: 0,
            width: SidebarDivider.Handle.width,
            height: frame.height,
        )
    }

    private func sidebarInsets(_ layout: PaneLayout, _ input: PaneLayout.Input) -> SidebarListView.Insets {
        SidebarListView.Insets(
            top: layout.sidebarTop,
            leading: layout.leadingInset,
            safeBottom: input.safeBottom,
            bottomGap: layout.sidebarBottomGap,
            footerLift: layout.sidebarFooterLift,
            listCover: layout.sidebarListCover,
        )
    }

    private func hideClosedSidebar() {
        guard layout?.sidebar == nil else { return }
        sidebar?.isHidden = true
    }

    private func closedSidebarFrame(width: CGFloat) -> CGRect {
        let isRightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        return CGRect(
            x: isRightToLeft ? view.bounds.width : -width,
            y: 0,
            width: width,
            height: view.bounds.height,
        )
    }

    private func makeSidebar() -> SidebarListView {
        let sidebar = SidebarListView(tabManager: tabManager, interface: interface)
        sidebar.isHidden = true
        sidebar.shouldGroupAccessibilityChildren = true
        sidebar.backgroundColor = AppTheme.shared.backgroundColor
        view.insertSubview(sidebar, aboveSubview: topStrip)
        self.sidebar = sidebar
        return sidebar
    }

    private func makeDivider() {
        let divider = SidebarDivider(in: view)
        divider.layout = { [weak self] in self?.layout }
        divider.pane = { [weak self] in self?.frontPane }
        divider.onDrag = { [weak self] width in
            guard let self else { return }
            draggedSidebarWidth = width
            layoutPanes()
        }
        divider.onCommit = { [weak self] width in self?.interface.sidebarWidth = Double(width) }
        divider.handle.isHidden = true
        view.addSubview(divider.handle)
        self.divider = divider
    }

    // MARK: - Welcome

    /// Over the terminals left from before, which come back below it. UIKit drops a presentation while the window is
    /// busy, and an alert that came first is answered first, so this tries again until it is taken.
    private func showWelcome() {
        guard interface.isWelcoming, interface.welcome == nil,
              view.window?.windowScene?.activationState == .foregroundActive
        else { return }
        if presentedViewController == nil {
            let welcome = WelcomeController { [weak self] in self?.welcomeDidClose() }
            present(welcome, animated: true)
            if welcome.presentingViewController != nil {
                interface.welcome = welcome
                return
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.showWelcome() }
    }

    private func welcomeDidClose() {
        interface.welcome = nil
        // Asked for meanwhile, by a file that was opened for example.
        settingsRequested(interface.showsSettingsSheet)
        focus.keyboardMayReturn()
    }

    // MARK: - Settings and Alerts

    /// How long a presentation waits for a menu or another page to be out of the way.
    private static let presentationLimit: TimeInterval = 2

    private func settingsRequested(_ isShown: Bool) {
        if isShown {
            guard settings == nil, !interface.isWelcoming else { return }
            focus.willBeCovered()
            let controller = SettingsController { [weak self] in self?.settingsDidClose() }
            settings = controller
            presentSettings(controller, until: CFAbsoluteTimeGetCurrent() + Self.presentationLimit)
        } else if let settings, settings.presentingViewController != nil, !settings.isBeingDismissed {
            settings.dismiss(animated: true)
        }
    }

    /// Over whatever is on top, the tab overview included. UIKit drops a presentation begun while another ends, so this
    /// tries again until it is taken.
    private func presentSettings(_ controller: UIViewController, until deadline: CFAbsoluteTime) {
        guard settings === controller, controller.presentingViewController == nil else { return }
        guard CFAbsoluteTimeGetCurrent() < deadline else {
            AppLog.warning(.app, "Settings was not presented: the window stayed busy")
            return settingsDidClose()
        }
        var top: UIViewController = self
        while let presented = top.presentedViewController {
            top = presented
        }
        if view.window != nil || top !== self, !top.isBeingDismissed, !top.isBeingPresented {
            top.present(controller, animated: true)
        }
        guard controller.presentingViewController == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak controller] in
            guard let controller else { return }
            self?.presentSettings(controller, until: deadline)
        }
    }

    private func settingsDidClose() {
        settings = nil
        interface.showsSettingsSheet = false
        focus.keyboardMayReturn()
        frontPane?.settingsDidClose()
    }

    /// Alerts are presented from here when nothing else is up, which is the only time they take the keyboard from a
    /// terminal.
    override func present(
        _ viewControllerToPresent: UIViewController,
        animated flag: Bool,
        completion: (() -> Void)? = nil,
    ) {
        if viewControllerToPresent is SystemAlert {
            focus.willBeCovered()
        }
        super.present(viewControllerToPresent, animated: flag, completion: completion)
    }

    /// A turn after the alert left, by when its button did what it does and another alert may be up.
    private func alertDidDisappear() {
        guard let window = view.window, prompts?.isShowing != true, !SystemAlert.isShowing(in: window) else {
            return
        }
        focus.keyboardMayReturn()
    }

    // MARK: - Checks

    private func scheduleRowCheck() {
        rowCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self, !isInTransition, view.window?.windowScene?.activationState == .foregroundActive else {
                return
            }
            frontPane?.checkRows(keyboard: keyboard.cover)
        }
        rowCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: check)
    }
}

// MARK: - Tabs of Other Windows

/// A tab of another window let go anywhere but on a list of tabs joins this one, last: a narrow window shows no list to
/// aim at. This window's own goes back to where it was.
extension TerminalRootController: UIDropInteractionDelegate {
    func dropInteraction(_: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        TabDragItem.outcome(of: session, in: tabManager) == .join
    }

    func dropInteraction(_: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        let joins = TabDragItem.outcome(of: session, in: tabManager) == .join
        return UIDropProposal(operation: joins ? .move : .cancel)
    }

    func dropInteraction(_: UIDropInteraction, performDrop session: UIDropSession) {
        TabDragItem.drop(session, in: tabManager, inSlotOf: nil)
    }
}
