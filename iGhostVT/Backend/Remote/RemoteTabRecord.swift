import Foundation

/// Remote tabs as they are written down: in their order, and which one was in front.
struct RemoteTabRecord: Codable, Equatable {
    struct Entry: Codable, Hashable {
        var hostID: String
        var sessionID: UInt64
    }

    private(set) var entries: [Entry] = []
    private(set) var activeIndex: Int?

    init() {}

    /// One window's tabs. A local tab is not recorded, nor one whose session the host has yet to name.
    init(tabs: [(hostID: String?, sessionID: UInt64?, isActive: Bool)]) {
        for tab in tabs {
            guard let hostID = tab.hostID, let sessionID = tab.sessionID else { continue }
            append(Entry(hostID: hostID, sessionID: sessionID), isActive: tab.isActive)
        }
    }

    /// Several windows' tabs as one list. A terminal in two of them counts where it comes first,
    /// and the first window with one of its tabs here in front says which is.
    init(joining records: [RemoteTabRecord]) {
        for record in records {
            let hasActive = activeIndex != nil
            for (index, entry) in record.entries.enumerated() where !entries.contains(entry) {
                append(entry, isActive: !hasActive && index == record.activeIndex)
            }
        }
    }

    mutating func append(_ entry: Entry, isActive: Bool = false) {
        if isActive {
            activeIndex = entries.count
        }
        entries.append(entry)
    }

    func filter(_ isIncluded: (Entry) -> Bool) -> RemoteTabRecord {
        var kept = RemoteTabRecord()
        for (index, entry) in entries.enumerated() where isIncluded(entry) {
            kept.append(entry, isActive: index == activeIndex)
        }
        return kept
    }
}

/// The remote tabs the person has open, whether or not a window shows them now. One leaves only when
/// it is closed, its session ends or its device is unpaired: a window that goes away, or the app
/// itself, leaves its tabs waiting for the next window to take.
struct RemoteTabBook {
    private(set) var record: RemoteTabRecord
    private var waiting: Set<RemoteTabRecord.Entry>

    /// `record` is the last run's: all of it waits for the launch window.
    init(lastRun record: RemoteTabRecord) {
        self.record = record
        waiting = Set(record.entries)
    }

    /// What the open windows show now, the one in front first.
    mutating func update(windows: [RemoteTabRecord], pairedHostIDs: Set<String>) {
        let open = RemoteTabRecord(joining: windows)
        // Opened again meanwhile, a tab is that window's, to close as well.
        waiting.subtract(open.entries)
        waiting = waiting.filter { pairedHostIDs.contains($0.hostID) }
        record = RemoteTabRecord(joining: [
            open.filter { pairedHostIDs.contains($0.hostID) },
            record.filter(waiting.contains),
        ])
    }

    /// The window is going away with these tabs still open in it.
    mutating func windowLeft(with tabs: RemoteTabRecord) {
        waiting.formUnion(tabs.entries)
        for entry in tabs.entries where !record.entries.contains(entry) {
            record.append(entry)
        }
    }

    /// Hands a new window every tab that waits for one, and never the same tab twice.
    mutating func claim(besides windows: [RemoteTabRecord], pairedHostIDs: Set<String>) -> RemoteTabRecord {
        update(windows: windows, pairedHostIDs: pairedHostIDs)
        defer { waiting = [] }
        return record.filter(waiting.contains)
    }
}
