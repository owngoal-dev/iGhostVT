//
//  TabManager.swift
//  iGhostVT
//

import Combine
import Foundation
import GhosttyTerminal

/// How a change of the tab list moves on screen.
enum TabMotion {
    /// Tabs come and go.
    case structure
    /// Tabs trade places.
    case smooth
}

/// Owns the tabs of one window and announces each change of them once, so all views animate together.
@MainActor
final class TabManager: ObservableObject {
    @Published private(set) var tabs: [TerminalTab] = [] {
        didSet {
            RemoteTabLedger.noteChange()
            noteChanged()
        }
    }

    @Published var activeTabID: UUID? {
        didSet {
            syncSurfaceVisibility()
            RemoteTabLedger.noteChange()
            if activeTabID != oldValue {
                noteChanged()
            }
        }
    }

    /// Sent once `tabs` and `activeTabID` hold their new values (`$tabs` publishes before); nil is not animated.
    let didChange = PassthroughSubject<TabMotion?, Never>()
    /// SwiftUI animates what is written inside it.
    static var animate: (TabMotion, () -> Void) -> Void = { _, body in body() }
    #if os(iOS)
        /// SwiftUI takes the keyboard down before the last tab goes, or its accessory bar would stay behind.
        static var willRemoveLastTabs: ([TerminalTab]) -> Void = { _ in }
    #endif

    private var isChanging = false
    private var hasUnsentChange = false

    /// Announces everything `body` does to the tabs as one change.
    private func change(_ motion: TabMotion?, _ body: () -> Void) {
        isChanging = true
        if let motion {
            Self.animate(motion, body)
        } else {
            body()
        }
        isChanging = false
        if hasUnsentChange {
            hasUnsentChange = false
            didChange.send(motion)
        }
    }

    private func noteChanged() {
        if isChanging {
            hasUnsentChange = true
        } else {
            didChange.send(nil)
        }
    }

    enum TabCloseOrigin: String {
        case keyCommand = "close-tab command"
        case closeButton = "close button"
        case middleClick = "middle click"
        case contextMenu = "context menu"
        case statusCard = "status card"
        case confirmation = "confirmed"
        case sessionEnded = "session ended"
    }

    @Published var closeRequest: TerminalTab?
    @Published private(set) var clipboardRequests: [(tab: TerminalTab.ID, request: TerminalClipboardConfirmationRequest)] = []

    private var networkSubscription: AnyCancellable?
    private var pairedHostsSubscription: AnyCancellable?
    private var groupingSubscription: AnyCancellable?

    init() {
        networkSubscription = NotificationCenter.default.publisher(for: NetworkPathWatcher.pathDidChange)
            .filter { $0.userInfo?[NetworkPathWatcher.isSatisfiedKey] as? Bool ?? true }
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.reconnectRemoteTabs() }
            }
        pairedHostsSubscription = NotificationCenter.default.publisher(for: PairedRemoteHostStore.didChange)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.owesRemoteTabs {
                        self.reopenRemoteTabs()
                    }
                    self.rearrange()
                    RemoteTabLedger.noteChange()
                }
            }
        if TabGrouping.isAvailable {
            groupingSubscription = UserDefaults.observeChanges({ TabGrouping.isEnabled }) { [weak self] enabled in
                if enabled {
                    self?.rearrange()
                }
            }
        }
        SessionActivityController.shared.register(self) { [weak self] in
            self.map {
                SessionActivityController.WindowSnapshot(
                    tabs: $0.tabs,
                    activeTabID: $0.activeTabID,
                )
            }
        }
    }

    func populate(moving moved: TabWindowMove.Source?, isOnlyWindow: Bool) {
        if let moved {
            take(moved)
            TabWindowMove.closeIfEmpty(moved.window)
            return
        }
        reopenRemoteTabs()
        if AppEdition.isRemoteOnly {
            if !isOnlyWindow, tabs.isEmpty, RemoteTabDefaults.preferredHostID != nil {
                newTab()
            }
            return
        }
        resumeLeftovers(openingFreshTab: !isOnlyWindow || SessionLaunch.opensNewSession, unasked: isOnlyWindow)
    }

    /// The paired devices could not be read when this window opened; its remote tabs come once they can.
    private var owesRemoteTabs = false

    private func reopenRemoteTabs() {
        let claimed = RemoteTabLedger.claim()
        owesRemoteTabs = claimed == nil
        guard let claimed, !claimed.entries.isEmpty else { return }
        AppLog.info(.tabs, "reopening \(claimed.entries.count) remote terminal(s) left open")
        let restored = claimed.entries.map { makeTab(resume: $0.sessionID, remoteHostID: $0.hostID) }
        let front = claimed.activeIndex.map { restored[$0] } ?? restored.last
        // Only the terminal about to be looked at may be taken from another device. The host already gives this device
        // back what its own last connection still holds (`RemoteClient.stamped`), so the others wait only on someone else.
        if activeTabID == nil {
            front?.store.takesOverOnFirstConnect = true
        }
        adoptBatch(restored, activating: front)
    }

    private var owedFreshTabIsUnasked: Bool?

    /// While the Mac helper is being replaced nothing is asked or opened: the scene calls again once it settles.
    func resumeLeftovers(openingFreshTab: Bool = false, unasked: Bool = false) {
        if openingFreshTab {
            owedFreshTabIsUnasked = unasked
        }
        guard MacLaunchAgent.shared.status != .rebinding else { return }
        DaemonSessionDirectory.shared.claimResumable { [weak self] resumable, answered in
            guard let self, answered || MacLaunchAgent.shared.status != .rebinding else { return }
            let held = Set(AppWindows.tabManagers().flatMap(\.tabs).compactMap(\.daemonSessionID))
                .union(tabs.compactMap(\.daemonSessionID))
            let resumable = resumable.filter { !held.contains($0.id) }
            guard !resumable.isEmpty else { return openOwedFreshTab() }
            owedFreshTabIsUnasked = nil
            AppLog.info(.tabs, "resuming \(resumable.count) terminal(s) left in the daemon")
            // A device may end a session it holds before its tab attaches, as in `adoptHeldSession`.
            adoptBatch(resumable.map { makeTab(resume: $0.id, closesIfSessionIsGone: $0.holder != nil) })
        }
    }

    func openOwedFreshTab() {
        guard let unasked = owedFreshTabIsUnasked else { return }
        owedFreshTabIsUnasked = nil
        if unasked {
            LaunchRequest.afterwards { [weak self] in
                // Its shell is the one chosen there.
                Welcome.afterwards { self?.openFreshTab() }
            }
        } else {
            openFreshTab()
        }
    }

    private func openFreshTab() {
        guard tabs.isEmpty else { return }
        newTab(.home)
    }

    private func adoptBatch(_ added: [TerminalTab], activating front: TerminalTab? = nil) {
        change(.structure) {
            insert(added)
            activeTabID = activeTabID ?? (front ?? added.last)?.id
        }
        if isSceneActive {
            for tab in tabs {
                tab.store.noteSceneActive()
            }
        }
        SessionActivityController.shared.refresh()
    }

    var activeTab: TerminalTab? {
        tabs.first { $0.id == activeTabID }
    }

    #if os(iOS)
        weak var windowScene: UIWindowScene?
    #endif

    func activate(_ tab: TerminalTab) {
        guard tabs.contains(where: { $0.id == tab.id }) else { return }
        activeTabID = tab.id
    }

    @discardableResult
    func openTab(attachingTo sessionID: UInt64, closesIfSessionIsGone: Bool = false) -> TerminalTab {
        adopt(makeTab(resume: sessionID, closesIfSessionIsGone: closesIfSessionIsGone))
    }

    @discardableResult
    func openRemoteTab(attachingTo sessionID: UInt64, hostID: String) -> TerminalTab {
        for manager in AppWindows.tabManagers() {
            guard let tab = manager.tabs.first(where: { $0.remoteHostID == hostID && $0.remoteSessionID == sessionID })
            else { continue }
            manager.activate(tab)
            if manager !== self {
                AppWindows.bringForward(manager)
            }
            if tab.store.isHeldElsewhere {
                tab.store.takeOver()
            }
            return tab
        }
        let tab = makeTab(resume: sessionID, remoteHostID: hostID)
        tab.store.takesOverOnFirstConnect = true
        return adopt(tab)
    }

    /// Shows a tab of another window here instead. That window detaches first, so the session is never in two tabs. The
    /// tab was attached to it (`TabWindowMove.canMerge`), so taking it over takes it from no other device.
    func take(_ source: TabWindowMove.Source, inSlotOf neighbor: TerminalTab? = nil) {
        let tab = source.tab
        guard let sessionID = tab.sessionID else { return }
        let moved = makeTab(resume: sessionID, remoteHostID: tab.remoteHostID)
        moved.store.takesOverOnFirstConnect = tab.isRemote
        moved.attributes.keepDroppedFiles(of: tab.attributes)
        source.window.detach(tab, reason: "handing off")
        adopt(moved, at: TabDrop.slot(of: neighbor?.id, in: tabs.map(\.id)))
    }

    /// Mirrors a session a device holds. The device may end it before this
    /// tab attaches, so a session gone by then closes the tab rather than
    /// opening a fresh shell in it.
    func adoptHeldSession(_ sessionID: UInt64) {
        adoptBatch([makeTab(resume: sessionID, closesIfSessionIsGone: true)])
    }

    func reattachReleased(_ sessionID: UInt64) {
        for tab in tabs where tab.daemonSessionID == sessionID && tab.store.isHeldElsewhere {
            tab.store.connect()
        }
    }

    func closeEnded(_ sessionID: UInt64) {
        for tab in tabs where tab.daemonSessionID == sessionID && tab.store.status != .connected {
            close(tab, from: .sessionEnded)
        }
    }

    func detach(_ tab: TerminalTab, reason: String = "detaching") {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        AppLog.info(.tabs, "\(reason) tab \(tab.id), session \(Self.describeSession(of: tab))")
        denyClipboardRequests(of: [tab])
        tab.detach()
        remove(at: index)
    }

    /// Pauses hidden tabs' surfaces to stop background display links; snapshots preview before hiding.
    private func syncSurfaceVisibility() {
        for tab in tabs {
            let visible = tab.id == activeTabID
            tab.store.isFrontTab = visible
            if tab.terminal.isSurfaceVisible != visible {
                if !visible {
                    tab.capturePreview()
                }
                tab.terminal.isSurfaceVisible = visible
                AppLog.verbose(.tabs, "tab \(tab.id) isSurfaceVisible=\(visible)")
            }
        }
    }

    func capturePreviews() {
        for tab in tabs {
            tab.capturePreview()
        }
    }

    private var isSceneActive = false

    func noteSceneActive() {
        isSceneActive = true
        AppLog.info(.tabs, "scene active, \(tabs.count) tab(s)")
        for tab in tabs {
            tab.store.noteSceneActive()
        }
    }

    func retryFailedTabs() {
        for tab in tabs {
            if tab.store.hasFailed {
                tab.store.connect()
            } else {
                tab.store.reconnectNowIfWaiting()
            }
        }
    }

    func armForegroundTakeover() {
        for tab in tabs {
            tab.store.armForegroundTakeover()
        }
    }

    func reconnectRemoteTabs() {
        for tab in tabs {
            tab.store.reconnectNow()
        }
    }

    private func makeTab(
        resume daemonSessionID: UInt64? = nil,
        closesIfSessionIsGone: Bool = false,
        inheritDirectoryFrom sourceSessionID: UInt64? = nil,
        startDirectory: String? = nil,
        remoteHostID: String? = nil,
    ) -> TerminalTab {
        let tab = TerminalTab(
            resumeDaemonSessionID: daemonSessionID,
            closesIfSessionIsGone: closesIfSessionIsGone,
            inheritDirectoryFrom: sourceSessionID,
            startDirectory: startDirectory,
            remoteHostID: remoteHostID,
        )
        if let remoteHostID {
            RemoteTabDefaults.noteOpened(onHostID: remoteHostID)
        }
        tab.terminal.onClipboardConfirmationRequest = { [weak self, store = tab.store, id = tab.id] request in
            if request.kind == .osc52Read {
                store.noteClipboardRead()
            }
            self?.clipboardRequests.append((id, request))
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
            tab.composer.asksAboutPaste = { [weak self, id = tab.id] in
                self?.clipboardRequests.contains { $0.tab == id && $0.request.kind == .paste } ?? false
            }
        #endif
        tab.onSessionExit = { [weak self, weak tab] in
            guard let self, let tab else { return }
            close(tab, from: .sessionEnded)
        }
        return tab
    }

    @discardableResult
    private func adopt(_ tab: TerminalTab, at index: Int? = nil) -> TerminalTab {
        change(.structure) {
            insert([tab], at: index)
            activeTabID = tab.id
        }
        if isSceneActive {
            tab.store.noteSceneActive()
        }
        SessionActivityController.shared.refresh()
        return tab
    }

    private func insert(_ added: [TerminalTab], at index: Int? = nil) {
        var updated = tabs
        updated.insert(contentsOf: added, at: index ?? updated.count)
        tabs = arranged(updated)
    }

    private var indexAfterActiveTab: Int? {
        tabs.firstIndex { $0.id == activeTabID }.map { $0 + 1 }
    }

    private func arranged(_ tabs: [TerminalTab]) -> [TerminalTab] {
        guard TabGrouping.isEnabled else { return tabs }
        let hosts = PairedRemoteHostStore.hosts.map { (id: $0.id, name: $0.displayName) }
        return TabGrouping.arranged(tabs, hostID: \.remoteHostID, hostOrder: TabGrouping.hostOrder(hosts))
    }

    private func rearrange() {
        let rearranged = arranged(tabs)
        guard rearranged.map(\.id) != tabs.map(\.id) else { return }
        change(.structure) {
            tabs = rearranged
        }
    }

    func finish(_ request: TerminalClipboardConfirmationRequest, allowed: Bool) {
        #if os(iOS) && !targetEnvironment(macCatalyst)
            if request.kind == .paste, let id = clipboardRequests.first(where: { $0.request === request })?.tab {
                tabs.first { $0.id == id }?.composer.pasteWasAllowed = allowed
            }
        #endif
        clipboardRequests.removeAll { $0.request === request }
    }

    /// Before these tabs let go of their sessions: nobody is left to ask, and the programs go on without them.
    private func denyClipboardRequests(
        of tabs: [TerminalTab],
        until deadline: Date = Date(timeIntervalSinceNow: clipboardAnswerLimit),
    ) {
        for (id, request) in clipboardRequests where tabs.contains(where: { $0.id == id }) {
            request.respond(allow: false)
        }
        for tab in tabs {
            tab.store.deliverClipboardAnswers(until: deadline)
        }
    }

    private static let clipboardAnswerLimit: TimeInterval = 0.3

    static func denyClipboardRequestsForQuit(_ managers: [TabManager]) {
        let deadline = Date(timeIntervalSinceNow: clipboardAnswerLimit)
        for manager in managers {
            manager.denyClipboardRequests(of: manager.tabs, until: deadline)
        }
    }

    enum Origin {
        case activeTab
        case home
        case session(UInt64)
        case directory(TerminalDirectory)
        case remote(hostID: String, directory: TerminalDirectory? = nil)

        var isRemote: Bool {
            if case .remote = self {
                return true
            }
            return false
        }
    }

    @discardableResult
    func newTab(_ origin: Origin = .activeTab, besideActiveTab: Bool = false) -> TerminalTab? {
        if AppEdition.isRemoteOnly, !origin.isRemote {
            guard let hostID = activeTab?.remoteHostID ?? RemoteTabDefaults.preferredHostID else {
                AppWindows.showRemoteAccess(in: self)
                return nil
            }
            let tab = if case .activeTab = origin, let activeTab, activeTab.remoteHostID == hostID {
                makeTab(besideRemote: activeTab, onHostID: hostID)
            } else {
                makeTab(remoteHostID: hostID)
            }
            return adopt(tab, at: besideActiveTab ? indexAfterActiveTab : nil)
        }
        let tab = switch origin {
        case .activeTab:
            if let activeTab, let hostID = activeTab.remoteHostID {
                makeTab(besideRemote: activeTab, onHostID: hostID)
            } else {
                makeTab(inheritDirectoryFrom: activeTab?.daemonSessionID)
            }
        case .home:
            makeTab()
        case let .session(sessionID):
            makeTab(inheritDirectoryFrom: sessionID)
        case let .directory(directory):
            makeTab(startDirectory: directory.path)
        case let .remote(hostID, directory):
            makeTab(startDirectory: directory?.path, remoteHostID: hostID)
        }
        return adopt(tab, at: besideActiveTab ? indexAfterActiveTab : nil)
    }

    /// A new shell right after `tab`, on its device and in its directory. Nothing else of the tab comes along.
    @discardableResult
    func duplicate(_ tab: TerminalTab) -> TerminalTab? {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return nil }
        let duplicate = makeTab(
            inheritDirectoryFrom: tab.sessionID,
            startDirectory: tab.currentDirectory?.path,
            remoteHostID: tab.remoteHostID,
        )
        return adopt(duplicate, at: index + 1)
    }

    private func makeTab(besideRemote tab: TerminalTab, onHostID hostID: String) -> TerminalTab {
        makeTab(
            inheritDirectoryFrom: tab.remoteSessionID,
            startDirectory: tab.currentDirectory?.path,
            remoteHostID: hostID,
        )
    }

    func close(_ tab: TerminalTab, from origin: TabCloseOrigin) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else {
            return
        }
        AppLog.info(.tabs, "closing tab \(tab.id) (\(origin.rawValue)), session \(Self.describeSession(of: tab))")
        tab.close()
        remove(at: index)
    }

    private func remove(at index: Int) {
        let id = tabs[index].id
        #if os(iOS)
            if tabs.count == 1 {
                Self.willRemoveLastTabs(tabs)
            }
        #endif
        change(.structure) {
            tabs.remove(at: index)
            if activeTabID == id {
                activeTabID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
            }
        }
        notifyTabsRemoved()
    }

    private func notifyTabsRemoved() {
        // Nothing is left to ask about these. A clipboard request let go of without an answer is denied.
        let open = Set(tabs.map(\.id))
        if let closeRequest, !open.contains(closeRequest.id) {
            self.closeRequest = nil
        }
        if clipboardRequests.contains(where: { !open.contains($0.tab) }) {
            clipboardRequests.removeAll { !open.contains($0.tab) }
        }
        SessionActivityController.shared.refresh()
        RemoteBackgroundGrace.noteTabsChanged()
    }

    func requestClose(_ tab: TerminalTab, from origin: TabCloseOrigin) {
        // Remote tabs held elsewhere or failed aren't attached here; detach directly without prompting.
        if tab.isRemote, tab.store.isHeldElsewhere || tab.store.hasFailed {
            let reason = tab.store.isHeldElsewhere ? "held elsewhere" : "failed to connect"
            AppLog.info(.tabs, "close of tab \(tab.id) (\(origin.rawValue)) \(reason): detaching")
            detach(tab)
            return
        }
        if tab.hasRunningProgram || tab.isRemote {
            AppLog.info(
                .tabs,
                "close of tab \(tab.id) (\(origin.rawValue)) awaits confirmation, session \(Self.describeSession(of: tab))"
            )
            closeRequest = tab
        } else {
            close(tab, from: origin)
        }
    }

    static func describeSession(of tab: TerminalTab) -> String {
        if let remoteHostID = tab.remoteHostID {
            return "remote \(remoteHostID)#\(tab.remoteSessionID.map(String.init) ?? "none")"
        }
        return tab.daemonSessionID.map(String.init) ?? "none"
    }

    /// Scene teardown: detaches all tabs so daemon shells survive for reattach.
    func detachAllTabs() {
        AppLog.info(
            .tabs,
            "scene gone, detaching \(tabs.count) tab(s), sessions \(tabs.map(Self.describeSession(of:)))"
        )
        Self.detachedLocalSessionIDs.formUnion(tabs.compactMap(\.daemonSessionID))
        RemoteTabLedger.windowLeft(self)
        owesRemoteTabs = false
        denyClipboardRequests(of: tabs)
        for tab in tabs {
            tab.detach()
        }
        change(nil) {
            tabs.removeAll()
            activeTabID = nil
        }
        DaemonSessionDirectory.shared.releaseResumableClaim()
        notifyTabsRemoved()
    }

    /// Tracks local sessions detached during scene disconnects so quit with keep-alive off still kills them.
    private static var detachedLocalSessionIDs: Set<UInt64> = []

    static func localSessionIDsForQuit(_ managers: [TabManager]) -> [UInt64] {
        let held = managers.flatMap(\.tabs).compactMap(\.daemonSessionID)
        return Array(detachedLocalSessionIDs.union(held)).sorted()
    }

    func closeAll() {
        AppLog.info(.tabs, "closing all \(tabs.count) tab(s), sessions \(tabs.map(Self.describeSession(of:)))")
        denyClipboardRequests(of: tabs.filter(\.isRemote))
        for tab in tabs {
            if tab.isRemote {
                tab.detach()
            } else {
                tab.close()
            }
        }
        #if os(iOS)
            Self.willRemoveLastTabs(tabs)
        #endif
        change(.structure) {
            tabs.removeAll()
            activeTabID = nil
        }
        notifyTabsRemoved()
    }

    var hasRunningPrograms: Bool {
        tabs.contains { !$0.isRemote && $0.hasRunningProgram }
    }

    func moveTab(_ tab: TerminalTab, toSlotOf destination: TerminalTab) {
        guard
            !TabGrouping.isEnabled || tab.remoteHostID == destination.remoteHostID,
            let from = tabs.firstIndex(where: { $0.id == tab.id }),
            let to = tabs.firstIndex(where: { $0.id == destination.id }),
            from != to
        else { return }
        var reordered = tabs
        reordered.insert(reordered.remove(at: from), at: to)
        change(.smooth) {
            tabs = reordered
        }
    }

    func activateAdjacentTab(offset: Int) {
        guard
            let activeTabID,
            let index = tabs.firstIndex(where: { $0.id == activeTabID })
        else { return }
        let next = (index + offset + tabs.count) % tabs.count
        self.activeTabID = tabs[next].id
    }
}
