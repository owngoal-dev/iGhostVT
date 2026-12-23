//
//  RecentDirectoryStore.swift
//  iGhostVT
//

import Combine
import Foundation

/// Persists daemon-reported shell directories (local and per remote host) with zoxide-style visit aging.
@MainActor
final class RecentDirectoryStore: ObservableObject {
    static let shared = RecentDirectoryStore()

    struct Entry: Codable, Hashable, Identifiable {
        var directory: TerminalDirectory
        var lastVisited: Date
        /// Aged visit score (`Double` still decodes integer values from earlier builds).
        var visitCount: Double

        var id: String {
            directory.path
        }
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var remoteEntries: [String: [Entry]] = [:]

    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled {
                clear()
            }
        }
    }

    private static let limit = 40
    private static let agingFactor = 0.9
    static let menuRowLimit = 8

    static let enabledKey = "RecentDirectories.enabled"
    static let entriesKey = "RecentDirectories.entries"
    static let remoteEntriesKey = "RecentDirectories.remoteEntries"

    private static let remoteLimit = 20
    static let remoteMenuRowLimit = 5

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        entries = Array((Self.load([Entry].self, from: defaults, forKey: Self.entriesKey) ?? []).prefix(Self.limit))
        remoteEntries = (Self.load([String: [Entry]].self, from: defaults, forKey: Self.remoteEntriesKey) ?? [:])
            .mapValues { Array($0.prefix(Self.remoteLimit)) }
    }

    private static func agingBudget(limit: Int) -> Double {
        Double(limit * 5)
    }

    func record(_ directory: TerminalDirectory, onHost hostID: String? = nil) {
        guard isEnabled, directory.path.hasPrefix("/") else { return }
        if let hostID {
            var updated = Self.visit(directory, in: remoteEntries[hostID] ?? [], limit: Self.remoteLimit)
            updated.sort { $0.lastVisited > $1.lastVisited }
            remoteEntries[hostID] = updated
            save(remoteEntries, forKey: Self.remoteEntriesKey)
            return
        }
        entries = Self.visit(directory, in: entries, limit: Self.limit)
        save(entries, forKey: Self.entriesKey)
    }

    private static func visit(_ directory: TerminalDirectory, in current: [Entry], limit: Int) -> [Entry] {
        var updated = current
        if let index = updated.firstIndex(where: { $0.directory.path == directory.path }) {
            // Refresh display spelling too (roothide jbroot can change under a fixed path).
            updated[index].directory = directory
            updated[index].lastVisited = Date()
            updated[index].visitCount += 1
        } else {
            updated.append(Entry(directory: directory, lastVisited: Date(), visitCount: 1))
        }
        if updated.count > limit {
            updated.sort { $0.lastVisited > $1.lastVisited }
            updated.removeLast(updated.count - limit)
        }
        if updated.reduce(0, { $0 + $1.visitCount }) > agingBudget(limit: limit) {
            for index in updated.indices {
                updated[index].visitCount *= agingFactor
            }
        }
        return updated
    }

    func menuDirectories(onHost hostID: String, excluding excluded: Set<String> = []) -> [TerminalDirectory] {
        menuDirectories(from: remoteEntries[hostID] ?? [], excluding: excluded, limit: Self.remoteMenuRowLimit)
    }

    func menuDirectories(excluding excluded: Set<String>) -> [TerminalDirectory] {
        menuDirectories(from: entries, excluding: excluded, limit: Self.menuRowLimit)
    }

    private func menuDirectories(
        from source: [Entry],
        excluding excluded: Set<String>,
        limit: Int,
    ) -> [TerminalDirectory] {
        guard isEnabled else { return [] }
        let offered = sorted(source)
            .map(\.directory)
            .filter { !excluded.contains($0.path) && !$0.isHome }
        return Array(offered.prefix(limit))
    }

    func sorted() -> [Entry] {
        sorted(entries)
    }

    private func sorted(_ entries: [Entry]) -> [Entry] {
        entries.sorted { first, second in
            if first.visitCount != second.visitCount {
                return first.visitCount > second.visitCount
            }
            if first.lastVisited != second.lastVisited {
                return first.lastVisited > second.lastVisited
            }
            return first.directory.path < second.directory.path
        }
    }

    func clear() {
        if !entries.isEmpty {
            entries = []
            save(entries, forKey: Self.entriesKey)
        }
        if !remoteEntries.isEmpty {
            remoteEntries = [:]
            save(remoteEntries, forKey: Self.remoteEntriesKey)
        }
    }

    func forget(host hostID: String) {
        guard remoteEntries.removeValue(forKey: hostID) != nil else { return }
        save(remoteEntries, forKey: Self.remoteEntriesKey)
    }

    private func save<Value: Encodable>(_ value: Value, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load<Value: Decodable>(
        _ type: Value.Type,
        from defaults: UserDefaults,
        forKey key: String
    ) -> Value? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
