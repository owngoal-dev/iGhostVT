//
//  TerminalTab.swift
//  iGhostVT
//

import Combine
import Foundation
import GhosttyTerminal

/// Owns one terminal, its state, its view and its daemon-backed session store.
@MainActor
final class TerminalTab: ObservableObject, Identifiable {
    let id = UUID()
    let terminal: TerminalViewState
    /// Held for as long as the tab: a view made again would lose what has scrolled away.
    private(set) var terminalView: LockableTerminalView?
    let customConfiguration: String
    let store: TerminalSessionStore
    let search: TerminalSearch
    let fontSize: TabFontSize
    let attributes: TabAttributes
    let lockedTouches = PassthroughSubject<Void, Never>()
    /// Sent once the title or the subtitle has changed; whether the new text may fade in.
    let retitles = PassthroughSubject<Bool, Never>()

    var lock: TabLock? {
        get { attributes.lock }
        set { attributes.lock = newValue }
    }

    var isLocked: Bool {
        get { attributes.isLocked }
        set { attributes.isLocked = newValue }
    }

    var isKeyboardLocked: Bool {
        get { attributes.isKeyboardLocked }
        set { attributes.isKeyboardLocked = newValue }
    }

    var onSessionExit: (() -> Void)?

    private let daemonSession: DaemonSessionBox
    private var statusObservation: AnyCancellable?
    private var activityObservation: AnyCancellable?
    private var titleObservation: AnyCancellable?
    private var resizeThrottleObservation: AnyCancellable?
    private var scrollBehaviorObservation: AnyCancellable?
    private var lockObservation: AnyCancellable?
    private var themeObservation: AnyCancellable?
    #if os(iOS) && !targetEnvironment(macCatalyst)
        private var keyboardBarObservation: AnyCancellable?
    #endif
    private var fontObservation: AnyCancellable?
    private var viewObservations: Set<AnyCancellable> = []

    private var sessionLock: TabLock?
    private var isLockUnsent = false
    private var sessionTitle: String?
    private var sessionFontOffset = 0
    private var isFontOffsetUnsent = false
    /// Preserves unknown attribute keys written by other clients when updating the whole dictionary.
    private var sessionOtherAttributes: [String: String] = [:]
    private var fontOffsetObservation: AnyCancellable?
    private var titleSyncObservation: AnyCancellable?

    private let endpoint: DaemonEndpoint

    var remoteHostID: String? {
        endpoint.remoteHostID
    }

    var isRemote: Bool {
        remoteHostID != nil
    }

    /// The session on whichever device runs it; only together with `remoteHostID` does it name one.
    var sessionID: UInt64? {
        daemonSession.id
    }

    /// Local daemon session ID (`nil` for remote tabs so local-only flows never mistake them).
    var daemonSessionID: UInt64? {
        isRemote ? nil : sessionID
    }

    var remoteSessionID: UInt64? {
        isRemote ? sessionID : nil
    }

    var currentDirectory: TerminalDirectory? {
        store.currentDirectory
    }

    var displayDirectory: String {
        currentDirectory?.label ?? TerminalDirectory.abbreviate(terminal.workingDirectory)
    }

    init(
        resumeDaemonSessionID: UInt64? = nil,
        closesIfSessionIsGone: Bool = false,
        inheritDirectoryFrom: UInt64? = nil,
        startDirectory: String? = nil,
        remoteHostID: String? = nil,
    ) {
        let daemonSession = DaemonSessionBox(id: resumeDaemonSessionID, closesIfGone: closesIfSessionIsGone)
        self.daemonSession = daemonSession
        let outputPosition = SessionOutputPosition()
        let endpoint: DaemonEndpoint = remoteHostID.map { .remote(hostID: $0) } ?? .local
        self.endpoint = endpoint
        let customConfiguration = GhosttyAppConfiguration.customConfiguration
        self.customConfiguration = customConfiguration
        let state = TerminalViewState(
            theme: GhosttyAppConfiguration.theme(custom: customConfiguration),
            terminalConfiguration: GhosttyAppConfiguration.terminal(custom: customConfiguration),
        )
        state.controller.setColorScheme(AppearancePreference.isDark ? .dark : .light)
        terminal = state
        let tabAttributes = TabAttributes()
        attributes = tabAttributes
        fontSize = TabFontSize(
            terminal: state,
            attributes: tabAttributes,
            customConfiguration: customConfiguration,
        )
        search = TerminalSearch(terminal: state)
        state.onOpenURL = { link, _ in Self.openLink(link) }
        let exitRelay = ProcessExitRelay()
        store = TerminalSessionStore(makeTransport: {
            let transport = XPCDaemonTransport(
                endpoint: endpoint,
                shellPath: UserDefaults.standard.string(forKey: "Shell.path"),
                resumeSessionID: daemonSession.id,
                reopensLostSession: !daemonSession.closesIfGone,
                inheritDirectoryFrom: inheritDirectoryFrom,
                startDirectory: startDirectory,
                outputPosition: outputPosition,
            )
            transport.onSessionExit = { id, status in
                AppLog.info(.tabs, "session \(id) ended on its own, status \(status); its tab closes")
                daemonSession.clear(ifMatches: id)
                exitRelay.fire(status)
                if !endpoint.isRemote {
                    Task { @MainActor in
                        DaemonSessionDirectory.shared.refresh()
                    }
                }
            }
            return transport
        })
        store.recentDirectoryHostID = remoteHostID
        store.reconnectsPatiently = remoteHostID != nil
        store.terminalIsDark = { [weak self, customConfiguration] in
            let inDarkMode = self?.isDarkAppearance ?? AppearancePreference.isDark
            return AppTheme.shared.isDark(
                inDarkMode: inDarkMode,
                customConfiguration: customConfiguration,
            )
        }
        if remoteHostID == nil {
            store.onHeldElsewhere = {
                HostSessionWatcher.shared.reconcile()
            }
        }
        exitRelay.handler = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                store.noteProcessExit(status: status)
                onSessionExit?()
            }
        }
        terminal.configuration = TerminalSurfaceOptions(
            backend: .inMemory(store.session),
            fontSize: fontSize.initialSize,
            resizeThrottleMilliseconds: Self.resizeThrottle(isShellInForeground: false),
            scrollBehavior: SmoothScrolling.behavior,
        )
        // Throttle and scrollBehavior sit outside surface identity: write both to `terminal.configuration`
        // (for a view still to come) and to `terminalView?.configuration` (for the live surface).
        resizeThrottleObservation = Publishers.CombineLatest(
            store.$status.removeDuplicates(),
            store.$isShellInForeground.removeDuplicates(),
        )
        .map { status, isShell in
            Self.resizeThrottle(
                isShellInForeground: TerminalSessionStore.isIdleAtPrompt(
                    status: status,
                    isShellInForeground: isShell,
                ),
            )
        }
        .removeDuplicates()
        .sink { [weak self] milliseconds in
            guard let self else { return }
            terminal.configuration.resizeThrottleMilliseconds = milliseconds
            terminalView?.configuration.resizeThrottleMilliseconds = milliseconds
        }
        scrollBehaviorObservation = UserDefaults.observeChanges({ SmoothScrolling.behavior }) { [weak self] behavior in
            self?.applyScrollBehavior(behavior)
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
            // Published on willSet: apply what was sent, not what the store still holds.
            keyboardBarObservation = KeyboardBarStore.shared.$entries.sink { [state] entries in
                KeyboardBarStore.apply(entries, to: state)
            }
        #endif
        themeObservation = AppTheme.shared.didChange.sink { [weak self, state] in
            state.controller.setTheme(GhosttyAppConfiguration.theme(custom: customConfiguration))
            guard let self else { return }
            store.refreshDesiredTheme()
            guard store.isFrontTab else { return }
            store.syncThemeReport()
        }
        fontObservation = TerminalFonts.shared.didChange.sink { [state] in
            state.controller.setTerminalConfiguration(GhosttyAppConfiguration.terminal(custom: customConfiguration))
        }
        AppLog.info(
            .tabs,
            "tab \(id) created, resume id \(resumeDaemonSessionID.map(String.init) ?? "none"); waiting for the surface's first viewport",
        )
        let titleAndDirectory = Publishers.Merge5(
            terminal.$title.removeDuplicates().map { _ in () },
            store.$inferredTitle.removeDuplicates().map { _ in () },
            store.$processName.removeDuplicates().map { _ in () },
            terminal.$workingDirectory.removeDuplicates().map { _ in () },
            store.$currentDirectory.removeDuplicates().map { _ in () },
        )
        // Throttle OSC 2 title floods so SwiftUI tab views don't re-layout thousands of times a second.
        titleObservation = titleAndDirectory
            .throttle(for: Self.retitleInterval, scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] in
                self?.publishRetitle()
            }
        titleSyncObservation = Publishers.Merge(
            terminal.$title.removeDuplicates().map { _ in () },
            store.$inferredTitle.removeDuplicates().map { _ in () },
        )
        .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
        .sink { [weak self] in
            self?.storeTitleInSession()
        }
        statusObservation = store.$status.sink { [weak self] status in
            guard status == .connected else { return }
            Task { @MainActor [weak self] in
                self?.recordDaemonSessionID()
            }
        }
        activityObservation = titleAndDirectory
            .merge(with: store.$status.removeDuplicates().map { _ in () })
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { _ in
                Task { @MainActor in
                    SessionActivityController.shared.refresh()
                }
            }
        lockObservation = attributes.$lock.removeDuplicates().sink { [weak self] lock in
            self?.storeLockInSession(lock)
            guard let view = self?.terminalView else { return }
            view.isInteractionLocked = lock == .interaction
            view.isSoftwareKeyboardLocked = lock == .keyboard
        }
        fontOffsetObservation = attributes.$fontOffset
            .removeDuplicates()
            .throttle(for: .milliseconds(500), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] offset in
                self?.storeFontOffsetInSession(offset)
            }
        store.onSessionAttributes = { [weak self] attributes, isResumed in
            self?.adoptSessionAttributes(attributes, isResumed: isResumed)
        }
        search.isAvailable = { [weak self] in
            self?.isCoveredByStatusAlert == false
        }
        search.terminalHasFocus = { [weak self] in
            self?.hasTerminalFocus ?? false
        }
        fontSize.currentFontSize = { [weak self] in
            self?.terminalView?.fontSize
        }
        terminal.makePlatformView = { [weak self] in
            self?.mountedTerminalView() ?? LockableTerminalView(frame: .zero)
        }
    }

    /// Only allow http(s) links so untrusted terminal output (including OSC 8) cannot invoke arbitrary URL schemes.
    private static func openLink(_ link: String) -> Bool {
        guard let url = URL(string: link),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false
        else { return false }
        openInSystem(url)
        return true
    }

    private func storeLockInSession(_ lock: TabLock?) {
        guard lock != sessionLock || isLockUnsent else { return }
        let fontOffset = isFontOffsetUnsent ? attributes.fontOffset : sessionFontOffset
        if !storeAttributesInSession(lock: lock, fontOffset: fontOffset) {
            isLockUnsent = true
        }
    }

    private func storeFontOffsetInSession(_ fontOffset: Int) {
        guard fontOffset != sessionFontOffset || isFontOffsetUnsent else { return }
        let lock = isLockUnsent ? self.lock : sessionLock
        if !storeAttributesInSession(lock: lock, fontOffset: fontOffset) {
            isFontOffsetUnsent = true
        }
    }

    private func storeTitleInSession() {
        guard titleForSession != sessionTitle, !isLockUnsent, !isFontOffsetUnsent else { return }
        storeAttributesInSession(lock: sessionLock, fontOffset: sessionFontOffset)
    }

    @discardableResult
    private func storeAttributesInSession(lock: TabLock?, fontOffset: Int) -> Bool {
        let title = titleForSession
        var attributes = sessionOtherAttributes
        attributes[iGhostVTSessionAttribute.lock] = lock?.sessionAttribute
        attributes[iGhostVTSessionAttribute.title] = title
        attributes[iGhostVTSessionAttribute.fontOffset] = fontOffset == 0 ? nil : String(fontOffset)
        guard store.setSessionAttributes(attributes) else { return false }
        sessionLock = lock
        sessionTitle = title
        sessionFontOffset = fontOffset
        isLockUnsent = false
        isFontOffsetUnsent = false
        return true
    }

    private var titleForSession: String? {
        let title = reportedTitle
        return title.isEmpty ? nil : String(title.prefix(256))
    }

    private func adoptSessionAttributes(_ attributes: [String: String], isResumed: Bool) {
        let held = TabLock(sessionAttribute: attributes[iGhostVTSessionAttribute.lock])
        let heldFontOffset = attributes[iGhostVTSessionAttribute.fontOffset].flatMap(Int.init) ?? 0
        sessionLock = held
        sessionTitle = attributes[iGhostVTSessionAttribute.title]
        sessionFontOffset = heldFontOffset
        sessionOtherAttributes = attributes.filter { !Self.ownedAttributeKeys.contains($0.key) }
        defer { storeTitleInSession() }
        if isResumed, !isLockUnsent {
            if lock != held {
                AppLog.info(
                    .tabs,
                    "tab \(id) takes the lock its session kept: \(held?.sessionAttribute ?? "none")",
                )
                lock = held
            }
        } else {
            storeLockInSession(lock)
        }
        if isResumed, !isFontOffsetUnsent {
            if self.attributes.fontOffset != heldFontOffset {
                AppLog.info(.tabs, "tab \(id) takes the font offset its session kept: \(heldFontOffset)")
            }
            fontSize.setOffset(heldFontOffset)
        } else {
            storeFontOffsetInSession(self.attributes.fontOffset)
        }
    }

    private static let ownedAttributeKeys: Set<String> = [
        iGhostVTSessionAttribute.lock,
        iGhostVTSessionAttribute.title,
        iGhostVTSessionAttribute.fontOffset,
    ]

    private static let retitleInterval: DispatchQueue.SchedulerTimeType.Stride = .milliseconds(250)

    private(set) var animatesRetitle = true
    private var lastRetitle = Date.distantPast

    private func publishRetitle() {
        let now = Date()
        animatesRetitle = now.timeIntervalSince(lastRetitle) >= 1
        lastRetitle = now
        objectWillChange.send()
        retitles.send(animatesRetitle)
    }

    var displayTitle: String {
        if !reportedTitle.isEmpty {
            return reportedTitle
        }
        return store.processName.isEmpty ? store.endpointDescription : store.processName
    }

    var secondaryTitle: String {
        let name = directoryName
        if let remoteHostName {
            return name.isEmpty ? remoteHostName : "\(name) · \(remoteHostName)"
        }
        return name
    }

    var directoryName: String {
        let directory = displayDirectory
        return directory.isEmpty ? "" : TerminalDirectory(path: directory).name
    }

    var remoteHostName: String? {
        endpoint.remoteHostName
    }

    var reportedTitle: String {
        [terminal.title, store.inferredTitle].first(where: OneLineText.hasVisibleText)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var hasLiveSession: Bool {
        daemonSession.id != nil || store.status == .connected
    }

    private func applyScrollBehavior(_ behavior: TerminalScrollBehavior) {
        guard terminal.configuration.scrollBehavior != behavior else { return }
        terminal.configuration.scrollBehavior = behavior
        terminalView?.configuration.scrollBehavior = behavior
    }

    private static func resizeThrottle(isShellInForeground: Bool) -> Double {
        isShellInForeground ? 0 : 128
    }

    var hasRunningProgram: Bool {
        guard hasLiveSession else { return false }
        return !store.isIdleAtPrompt
    }

    var isCoveredByStatusAlert: Bool {
        if !MacLaunchAgent.shared.isReady {
            return true
        }
        if case .failed = store.status {
            return true
        }
        return store.isHeldElsewhere
    }

    @Published private(set) var previewImage: PlatformImage?

    /// Captures only while visible: a paused surface's picture is empty, not `nil`, and so is that of a terminal with
    /// nothing in it yet, as when Open All goes past it. Without a picture the card shows the text, not an older picture.
    func capturePreview() {
        guard terminal.isSurfaceVisible, let terminalView, terminalView.window != nil else { return }
        previewImage = store.hasOutput ? terminalView.picture() : nil
    }

    func clearScreen() {
        guard terminal.performBindingAction("clear_screen") else { return }
        // An off-screen surface draws no new picture, so its card falls back to text. The engine clears on its own
        // thread and reports nothing for such a surface: only a short wait gets the text after the clear.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !terminal.isSurfaceVisible || terminalView?.window == nil else { return }
            previewImage = nil
        }
    }

    func pasteDroppedFile(_ file: DroppedFile) async {
        for _ in 0 ..< 20 where terminalView == nil {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let view = terminalView else {
            AppLog.warning(.drop, "dropped file not pasted: the tab has no surface")
            return
        }
        guard await store.waitUntilConnected() else {
            AppLog.warning(.drop, "dropped file not pasted: the tab never connected")
            return
        }
        view.paste(text: DropContent.shellEscaped(file.path) + " ")
        attributes.noteDropped(paths: [file.path], isRemote: file.isRemote)
    }

    func snapshotPreview() -> String {
        store.session.readViewportText() ?? ""
    }

    func close() {
        let transport = store.activeTransport as? XPCDaemonTransport
        if let transport {
            transport.closeSession()
        } else if let id = daemonSession.id {
            XPCDaemonTransport.killSession(id, at: endpoint)
        }
        if remoteHostID != nil {
            store.disconnect()
            return
        }
        if let id = transport?.currentSessionID ?? daemonSession.id {
            DaemonSessionDirectory.shared.evict(id)
        }
        store.disconnect()
        DaemonSessionDirectory.shared.refresh()
    }

    private var isDarkAppearance: Bool {
        switch AppearancePreference.current {
        case .light:
            false
        case .dark:
            true
        case .system:
            #if os(macOS)
                if let view = terminalView, view.window != nil {
                    view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                } else {
                    AppearancePreference.isDark
                }
            #else
                if let view = terminalView,
                   view.window != nil,
                   view.traitCollection.userInterfaceStyle != .unspecified
                {
                    view.traitCollection.userInterfaceStyle == .dark
                } else {
                    AppearancePreference.isDark
                }
            #endif
        }
    }

    func detach() {
        store.disconnect()
    }

    private func recordDaemonSessionID() {
        guard
            let transport = store.activeTransport as? XPCDaemonTransport,
            let id = transport.currentSessionID
        else { return }
        daemonSession.id = id
        daemonSession.closesIfGone = false
        // A reconnect to the same session must not rebuild an open menu.
        if attributes.sessionID != id {
            attributes.sessionID = id
        }
        if isRemote {
            RemoteTabLedger.noteChange()
        } else {
            DaemonSessionDirectory.shared.refresh()
        }
    }
}

extension TerminalTab {
    /// The tab's terminal view, made and connected the first time it is asked for.
    func mountedTerminalView() -> LockableTerminalView {
        if let terminalView {
            return terminalView
        }
        let view = LockableTerminalView(frame: .zero)
        terminalView = view
        view.awaitConnection = { [weak self] in
            await self?.store.waitUntilConnected() ?? false
        }
        view.terminalColumns = { [weak self] in
            self?.store.viewportColumns
        }
        view.isInteractionLocked = isLocked
        view.isSoftwareKeyboardLocked = isKeyboardLocked
        view.onLockedTouch = { [weak self] in
            self?.lockedTouches.send()
        }
        view.onFind = { [weak self] needle in
            self?.search.present(needle: needle)
        }
        view.onColorAppearanceChange = { [weak self] in
            guard let self else { return }
            store.refreshDesiredTheme()
            guard store.isFrontTab else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, store.isFrontTab else { return }
                store.syncThemeReport()
            }
        }
        view.onDroppedPaths = { [weak self] paths in
            guard let self else { return }
            attributes.noteDropped(paths: paths, isRemote: remoteHostID != nil)
        }
        if let hostID = remoteHostID {
            view.uploadDroppedFiles = { [weak self] files in
                guard let self else { return files.map { _ in nil } }
                return await store.uploadDroppedFiles(files, to: .remote(hostID: hostID))
            }
        }
        view.delegate = terminal
        view.controller = terminal.controller
        view.configuration = terminal.configuration
        terminal.$isSurfaceVisible
            .removeDuplicates()
            .sink { [weak view] in view?.setSurfaceVisible($0) }
            .store(in: &viewObservations)
        #if os(iOS) && !targetEnvironment(macCatalyst)
            terminal.$inputAccessoryItems
                .map { $0 ?? TerminalInputAccessoryItem.defaultItems }
                .removeDuplicates()
                .sink { [weak view] in view?.inputAccessoryItems = $0 }
                .store(in: &viewObservations)
        #endif
        return view
    }

    /// Makes the terminal the first responder now; false when its view is in no window.
    @discardableResult
    func focusTerminal() -> Bool {
        guard let terminalView, let window = terminalView.window else { return false }
        #if os(macOS)
            return window.makeFirstResponder(terminalView)
        #else
            return hasTerminalFocus || terminalView.becomeFirstResponder()
        #endif
    }

    var hasTerminalFocus: Bool {
        #if os(macOS)
            guard let terminalView else { return false }
            return terminalView.window?.firstResponder === terminalView
        #else
            return terminalView?.isFirstResponder ?? false
        #endif
    }
}

private final class ProcessExitRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var _handler: (@Sendable (Int32) -> Void)?

    var handler: (@Sendable (Int32) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _handler
        }
        set {
            lock.lock()
            _handler = newValue
            lock.unlock()
        }
    }

    func fire(_ status: Int32) {
        handler?(status)
    }
}

private final class DaemonSessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _id: UInt64?
    private var _closesIfGone: Bool

    init(id: UInt64?, closesIfGone: Bool = false) {
        _id = id
        _closesIfGone = closesIfGone
    }

    var closesIfGone: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _closesIfGone
        }
        set {
            lock.lock()
            _closesIfGone = newValue
            lock.unlock()
        }
    }

    var id: UInt64? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _id
        }
        set {
            lock.lock()
            _id = newValue
            lock.unlock()
        }
    }

    func clear(ifMatches id: UInt64) {
        lock.lock()
        if _id == id {
            _id = nil
        }
        lock.unlock()
    }
}
