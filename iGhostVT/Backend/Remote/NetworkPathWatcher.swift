//
//  NetworkPathWatcher.swift
//  iGhostVT
//

import Foundation
import Network

/// Broadcasts debounced network path changes so remote links probe immediately and tabs retry when connectivity returns.
final class NetworkPathWatcher: @unchecked Sendable {
    static let shared = NetworkPathWatcher()

    static let pathDidChange = Notification.Name("wiki.qaq.ighostvt.network-path-changed")
    static let isSatisfiedKey = "isSatisfied"

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "wiki.qaq.ighostvt.network-path")
    private let lock = NSLock()
    /// Defaults to true so startup never blocks connects before the first path report.
    private var satisfied = true
    private var signature: String?
    private var settleGeneration = 0

    /// Debounces rapid interface transitions during handovers.
    private static let settleDelay: TimeInterval = 0.4

    var isSatisfied: Bool {
        lock.withLock { satisfied }
    }

    private init() {}

    /// Starts watching; idempotent, and cheap enough to call at launch.
    func start() {
        lock.withLock {
            guard monitor.pathUpdateHandler == nil else { return }
            monitor.pathUpdateHandler = { [weak self] path in
                self?.pathChanged(path)
            }
            monitor.start(queue: queue)
        }
    }

    private func pathChanged(_ path: NWPath) {
        let isSatisfied = path.status == .satisfied
        let signature = isSatisfied
            ? path.availableInterfaces.map(\.name).joined(separator: ",")
            : "unsatisfied"
        let previous = lock.withLock {
            defer {
                self.signature = signature
                satisfied = isSatisfied
            }
            return self.signature
        }
        // The first report is where the device already was, not a change.
        guard let previous, previous != signature else { return }
        AppLog.info(.transport, "network path: \(signature)")
        settleGeneration += 1
        let generation = settleGeneration
        queue.asyncAfter(deadline: .now() + Self.settleDelay) { [weak self] in
            guard let self, settleGeneration == generation else { return }
            let settled = self.isSatisfied
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: Self.pathDidChange,
                    object: nil,
                    userInfo: [Self.isSatisfiedKey: settled],
                )
            }
        }
    }
}
