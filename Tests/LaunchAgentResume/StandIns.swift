import Combine
import Foundation
import GhosttyTerminal

// The helper, the tabs, and what else TabManager.swift names.

@MainActor
enum Helper {
    static var held: [UInt64] = []
    static var questions = 0
}

enum XPCDaemonTransport {
    struct SessionSummary: Equatable, Sendable {
        let id: UInt64
        var isAttached = false
        var holder: String?
    }

    @MainActor
    static func listSessions(completion: @escaping @Sendable ([SessionSummary]?) -> Void) {
        Helper.questions += 1
        let rows = Helper.held.map { SessionSummary(id: $0) }
        DispatchQueue.main.async { completion(rows) }
    }
}

@MainActor
final class MacLaunchAgent {
    enum Status: Equatable {
        case needsApproval, rebinding, enabled
        case failed(String)
    }

    static let shared = MacLaunchAgent()
    @Published var status = Status.rebinding
}

@MainActor
final class HostSessionWatcher {
    static let shared = HostSessionWatcher()
    var checks = 0

    func check() {
        guard MacLaunchAgent.shared.status != .rebinding else { return }
        checks += 1
    }
}

@MainActor
final class TerminalTab: Identifiable {
    struct Directory {
        let path: String
    }

    @MainActor
    final class Store {
        var activations = 0
        var hasFailed = false
        var isHeldElsewhere = false
        var isFrontTab = false
        var takesOverOnFirstConnect = false
        var status = Status.connected

        enum Status { case connected }

        func noteSceneActive() {
            activations += 1
        }

        func connect() {}
        func reconnectNow() {}
        func reconnectNowIfWaiting() {}
        func armForegroundTakeover() {}
        func takeOver() {}
        func noteClipboardRead() {}
        func deliverClipboardAnswers(until _: Date) {}
    }

    @MainActor
    final class Terminal {
        var isSurfaceVisible = false
        var onClipboardConfirmationRequest: ((TerminalClipboardConfirmationRequest) -> Void)?
    }

    @MainActor
    final class Attributes {
        func keepDroppedFiles(of _: Attributes) {}
    }

    let id = UUID()
    let sessionID: UInt64?
    let remoteHostID: String?
    let inheritsDirectoryFrom: UInt64?
    let startDirectory: String?
    let store = Store(), terminal = Terminal(), attributes = Attributes()
    var onSessionExit: (() -> Void)?
    var currentDirectory: Directory?
    var hasRunningProgram = false

    var isRemote: Bool {
        remoteHostID != nil
    }

    var daemonSessionID: UInt64? {
        isRemote ? nil : sessionID
    }

    var remoteSessionID: UInt64? {
        isRemote ? sessionID : nil
    }

    init(
        resumeDaemonSessionID: UInt64?,
        closesIfSessionIsGone _: Bool,
        inheritDirectoryFrom: UInt64?,
        startDirectory: String?,
        remoteHostID: String?,
    ) {
        sessionID = resumeDaemonSessionID
        inheritsDirectoryFrom = inheritDirectoryFrom
        self.startDirectory = startDirectory
        self.remoteHostID = remoteHostID
    }

    func capturePreview() {}
    func detach() {}
    func close() {}
}

struct TerminalDirectory {
    let path: String
}

@MainActor
enum AppWindows {
    static var managers: [TabManager] = []

    static func tabManagers() -> [TabManager] {
        managers
    }

    static func bringForward(_: TabManager) {}
    static func showRemoteAccess(in _: TabManager) {}
}

@MainActor
enum TabWindowMove {
    struct Source {
        let tab: TerminalTab
        let window: TabManager
    }

    static func closeIfEmpty(_: TabManager) {}
}

@MainActor
enum RemoteTabLedger {
    struct Claim {
        struct Entry {
            let sessionID: UInt64?
            let hostID: String
        }

        var entries: [Entry] = []
        var activeIndex: Int?
    }

    static func claim() -> Claim? {
        Claim()
    }

    static func noteChange() {}
    static func windowLeft(_: TabManager) {}
}

@MainActor
final class SessionActivityController {
    struct WindowSnapshot {
        let tabs: [TerminalTab]
        let activeTabID: UUID?
    }

    static let shared = SessionActivityController()

    func register(_: TabManager, _: @escaping () -> WindowSnapshot?) {}
    func refresh() {}
}

enum RemoteTabDefaults {
    static let preferredHostID: String? = nil
    static func noteOpened(onHostID _: String) {}
}

enum PairedRemoteHostStore {
    static let didChange = Notification.Name("pairedHosts")
    static let hosts: [(id: String, displayName: String)] = []
}

enum NetworkPathWatcher {
    static let pathDidChange = Notification.Name("networkPath")
    static let isSatisfiedKey = "satisfied"
}

@MainActor
enum RemoteBackgroundGrace {
    static func noteTabsChanged() {}
}

enum AppEdition {
    static let isRemoteOnly = false
}

enum AppLog {
    enum Category { case tabs }
    static func info(_: Category, _: @autoclosure () -> String) {}
    static func verbose(_: Category, _: @autoclosure () -> String) {}
}
