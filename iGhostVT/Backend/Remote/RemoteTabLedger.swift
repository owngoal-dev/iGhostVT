import Foundation

/// Keeps the remote tabs the person has open on disk (`RemoteTabBook`), so that however the app
/// ends, the next launch window reattaches them, and so does the next window while it runs.
@MainActor
enum RemoteTabLedger {
    private static let key = "Remote.openTabs"
    private static var book: RemoteTabBook?
    private static var isSaveDue = false

    /// A window's tabs changed. Written down once what is running now is through, so a tab that
    /// moves to another window is never seen missing from both.
    static func noteChange() {
        guard !isSaveDue else { return }
        isSaveDue = true
        Task { @MainActor in
            isSaveDue = false
            save()
        }
    }

    static func save() {
        guard let pairedHostIDs, var book = loadedBook() else { return }
        book.update(windows: windows, pairedHostIDs: pairedHostIDs)
        keep(book)
    }

    /// Before a window that is going away lets go of its tabs: they stay the person's open tabs.
    static func windowLeft(_ manager: TabManager) {
        guard var book = loadedBook() else { return }
        book.windowLeft(with: record(of: manager))
        keep(book)
    }

    /// The tabs no window has, for the one that asks to reopen; nil while the paired devices
    /// cannot be read, when nothing here can be told either.
    static func claim() -> RemoteTabRecord? {
        guard let pairedHostIDs, var book = loadedBook() else { return nil }
        let claimed = book.claim(besides: windows, pairedHostIDs: pairedHostIDs)
        keep(book)
        return claimed
    }

    private static var pairedHostIDs: Set<String>? {
        PairedRemoteHostStore.knownHosts.map { Set($0.map(\.id)) }
    }

    private static var windows: [RemoteTabRecord] {
        ShortcutBridge.tabManagers().map(record(of:))
    }

    private static func record(of manager: TabManager) -> RemoteTabRecord {
        RemoteTabRecord(tabs: manager.tabs.map { tab in
            (tab.remoteHostID, tab.remoteSessionID, tab.id == manager.activeTabID)
        })
    }

    /// iOS keeps the defaults from being read for as long as the paired devices, so they are only
    /// taken at their word once those can be.
    private static func loadedBook() -> RemoteTabBook? {
        if let book {
            return book
        }
        guard PairedRemoteHostStore.knownHosts != nil else { return nil }
        let lastRun = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(RemoteTabRecord.self, from: $0) }
        let loaded = RemoteTabBook(lastRun: lastRun ?? RemoteTabRecord())
        book = loaded
        return loaded
    }

    private static func keep(_ changed: RemoteTabBook) {
        let isWritten = changed.record == book?.record
        book = changed
        guard !isWritten, let data = try? JSONEncoder().encode(changed.record) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

/// The device a new tab opens on in Ghost Remote when nothing else names
/// one: the one the last remote tab was opened on.
enum RemoteTabDefaults {
    private static let key = "Remote.lastHostID"

    static func noteOpened(onHostID hostID: String) {
        UserDefaults.standard.set(hostID, forKey: key)
    }

    /// The last device used while it is still paired, else one the browser
    /// can see right now, else any paired device; nil with none paired.
    @MainActor
    static var preferredHostID: String? {
        let paired = PairedRemoteHostStore.hosts
        if let last = UserDefaults.standard.string(forKey: key), paired.contains(where: { $0.id == last }) {
            return last
        }
        return RemoteHostDirectory.shared.reachablePaired.first?.id ?? paired.first?.id
    }
}
