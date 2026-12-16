import Foundation
import UIKit
@preconcurrency import XPC

/// Keeps host windows synchronized with sessions opened, taken, or released by remote clients via `watchSessions`.
@MainActor
final class HostSessionWatcher {
    static let shared = HostSessionWatcher()

    private var link: DaemonLink?
    private var isEnabled = false
    private var observer: NSObjectProtocol?
    private let queue = DispatchQueue(label: "wiki.qaq.ighostvt.client.watch", qos: .utility)

    private init() {}

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main,
        ) { _ in
            MainActor.assumeIsolated { HostSessionWatcher.shared.check() }
        }
        check()
    }

    /// A status read anywhere: the switch is what decides.
    func update(_ status: RemoteAccessStatus) {
        guard !status.isUnavailable else { return }
        RemoteHostDirectory.shared.noteOwnHostID(status.hostID)
        SessionKeepAlive.noteRemoteAccess(status.isEnabled)
        setEnabled(status.isEnabled)
    }

    func check() {
        guard MacLaunchAgent.shared.status != .rebinding else { return }
        Task {
            await update(RemoteAccessControl.status())
            reconcile()
        }
    }

    private func setEnabled(_ enabled: Bool) {
        let wasEnabled = isEnabled
        isEnabled = enabled
        if enabled {
            connectIfNeeded()
        } else {
            link?.cancel()
            link = nil
            // The helper is stopping and its devices letting go, with no
            // link left to hear it: look once they have.
            if wasEnabled {
                Task {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    reconcile()
                }
            }
        }
    }

    private func connectIfNeeded() {
        guard link == nil, let link = XPCDaemonLink(queue: queue) else { return }
        self.link = link
        link.activate { event in
            switch event {
            case let .message(message):
                let box = XPCBox(message)
                Task { @MainActor in HostSessionWatcher.shared.handle(box.object) }
            case .lost:
                Task { @MainActor in HostSessionWatcher.shared.lost(link) }
            }
        }
        let hello = XPCWire.message(.hello)
        xpc_dictionary_set_bool(hello, iGhostVTWireKey.watchSessions, true)
        link.send(hello) { _ in
            Task { @MainActor in HostSessionWatcher.shared.reconcile() }
        }
    }

    func reconcile() {
        guard MacLaunchAgent.shared.status != .rebinding else { return }
        XPCDaemonTransport.listSessions { rows in
            Task { @MainActor in HostSessionWatcher.shared.apply(rows) }
        }
    }

    private func apply(_ rows: [XPCDaemonTransport.SessionSummary]?) {
        guard let rows else { return }
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let managers = ShortcutBridge.tabManagers()
        for manager in managers {
            for tab in manager.tabs where tab.store.isHeldElsewhere {
                guard let id = tab.daemonSessionID else { continue }
                if let row = byID[id] {
                    if !row.isAttached {
                        manager.reattachReleased(id)
                    }
                } else {
                    manager.closeEnded(id)
                }
            }
        }
        let shown = Set(managers.flatMap(\.tabs).compactMap(\.daemonSessionID))
        for row in rows where row.holder != nil && !shown.contains(row.id) {
            managers.first?.adoptHeldSession(row.id)
        }
    }

    private func lost(_ dead: DaemonLink) {
        guard link === dead else { return }
        dead.cancel()
        link = nil
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if isEnabled {
                connectIfNeeded()
            }
        }
    }

    private func handle(_ message: xpc_object_t) {
        guard xpc_get_type(message) == iGhostVTXPC.typeDictionary,
              let event = iGhostVTEvent(rawValue: xpc_dictionary_get_uint64(message, iGhostVTWireKey.event))
        else { return }
        let sessionID = xpc_dictionary_get_uint64(message, iGhostVTWireKey.sessionID)
        switch event {
        case .sessionOpened:
            showOpened(sessionID, holder: XPCWire.string(iGhostVTWireKey.holder, in: message) ?? "")
        case .sessionReleased:
            for manager in ShortcutBridge.tabManagers() {
                manager.reattachReleased(sessionID)
            }
        case .sessionExit:
            for manager in ShortcutBridge.tabManagers() {
                manager.closeEnded(sessionID)
            }
        case .output, .processName, .sessionTaken:
            break
        }
    }

    private func showOpened(_ sessionID: UInt64, holder: String) {
        let managers = ShortcutBridge.tabManagers()
        if let tab = managers.flatMap(\.tabs).first(where: { $0.daemonSessionID == sessionID }) {
            tab.store.noteHolder(holder)
            return
        }
        managers.first?.adoptHeldSession(sessionID)
    }
}
