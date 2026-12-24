//
//  TabGrouping.swift
//  iGhostVT
//

import Foundation

/// Groups tabs by host (local first, then paired devices sorted by name).
enum TabGrouping {
    static let key = "Tabs.groupByDevice"

    static var isAvailable: Bool {
        #if os(macOS) || targetEnvironment(macCatalyst)
            return true
        #else
            return false
        #endif
    }

    static var isEnabled: Bool {
        isAvailable && UserDefaults.standard.bool(forKey: key)
    }

    struct Group<Item> {
        var hostID: String?
        var items: [Item]

        var key: String {
            hostID.map { "host:" + $0 } ?? "local"
        }
    }

    static func hostOrder(_ hosts: [(id: String, name: String)]) -> [String] {
        hosts.sorted { lhs, rhs in
            switch lhs.name.localizedStandardCompare(rhs.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.id < rhs.id
            }
        }
        .map(\.id)
    }

    static func arranged<Item>(_ items: [Item], hostID: (Item) -> String?, hostOrder: [String]) -> [Item] {
        var rank: [String: Int] = [:]
        for host in hostOrder where rank[host] == nil {
            rank[host] = rank.count
        }
        for item in items {
            if let host = hostID(item), rank[host] == nil {
                rank[host] = rank.count
            }
        }
        func position(_ item: Item) -> Int {
            hostID(item).map { 1 + rank[$0, default: rank.count] } ?? 0
        }
        return items.enumerated()
            .sorted { (position($0.element), $0.offset) < (position($1.element), $1.offset) }
            .map(\.element)
    }

    static func groups<Item>(_ items: [Item], hostID: (Item) -> String?) -> [Group<Item>] {
        var groups: [Group<Item>] = []
        for item in items {
            let host = hostID(item)
            if let index = groups.firstIndex(where: { $0.hostID == host }) {
                groups[index].items.append(item)
            } else {
                groups.append(Group(hostID: host, items: [item]))
            }
        }
        return groups
    }
}
