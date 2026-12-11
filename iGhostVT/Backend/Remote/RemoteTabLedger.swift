import Foundation

/// Persists open remote tabs across launches so the first launch window can reattach them.
@MainActor
enum RemoteTabLedger {
    struct Entry: Codable, Equatable {
        var hostID: String
        var sessionID: UInt64
    }

    private struct Record: Codable {
        var entries: [Entry]
        var activeIndex: Int?
    }

    private static let key = "Remote.openTabs"
    /// Claimed once per process by the launch window.
    private static var isClaimed = false

    static func save(_ managers: [TabManager]) {
        var entries: [Entry] = []
        var activeIndex: Int?
        for manager in managers {
            for tab in manager.tabs {
                guard let hostID = tab.remoteHostID, let sessionID = tab.remoteSessionID else { continue }
                if activeIndex == nil, tab.id == manager.activeTabID {
                    activeIndex = entries.count
                }
                entries.append(Entry(hostID: hostID, sessionID: sessionID))
            }
        }
        guard let data = try? JSONEncoder().encode(Record(entries: entries, activeIndex: activeIndex)) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// The last record, once per launch, minus devices no longer paired.
    static func claim() -> (entries: [Entry], activeIndex: Int?) {
        guard !isClaimed else { return ([], nil) }
        isClaimed = true
        guard let data = UserDefaults.standard.data(forKey: key),
              let record = try? JSONDecoder().decode(Record.self, from: data)
        else { return ([], nil) }
        let paired = Set(PairedRemoteHostStore.hosts.map(\.id))
        var entries: [Entry] = []
        var activeIndex: Int?
        for (index, entry) in record.entries.enumerated() where paired.contains(entry.hostID) {
            if index == record.activeIndex {
                activeIndex = entries.count
            }
            entries.append(entry)
        }
        return (entries, activeIndex)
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
