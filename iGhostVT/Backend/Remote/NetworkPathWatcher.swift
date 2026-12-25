//
//  NetworkPathWatcher.swift
//  iGhostVT
//

import Foundation
import Network

/// Broadcasts debounced network path changes so remote links probe immediately and tabs retry when connectivity returns.
final class NetworkPathWatcher: @unchecked Sendable {
    static let shared = NetworkPathWatcher()

    static let pathDidChange = Notification.Name("\(AppEdition.identifierPrefix).network-path-changed")
    static let isSatisfiedKey = "isSatisfied"
    /// True when the settled path is expensive (cellular, a personal
    /// hotspot) or constrained (Low Data Mode).
    static let isExpensiveKey = "isExpensive"

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "\(AppEdition.identifierPrefix).network-path")
    private let lock = NSLock()
    /// Defaults to true so startup never blocks connects before the first path report.
    private var satisfied = true
    private var expensive = false
    private var network: String?
    private var signature: String?
    private var settleGeneration = 0

    /// Debounces rapid interface transitions during handovers.
    private static let settleDelay: TimeInterval = 0.4

    var isSatisfied: Bool {
        lock.withLock { satisfied }
    }

    /// The network the device is on (`RemotePathFile.network(of:)`), as of
    /// the last report, undebounced: nil before the first, and with none.
    static var network: String? {
        shared.lock.withLock { shared.network }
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
        let isExpensive = path.isExpensive || path.isConstrained
        let network = RemotePathFile.network(of: path)
        let signature = isSatisfied
            ? path.availableInterfaces.map(\.name).joined(separator: ",")
            : "unsatisfied"
        let previous = lock.withLock {
            defer {
                self.signature = signature
                satisfied = isSatisfied
                expensive = isExpensive
                self.network = network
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
            let (settled, isExpensive) = lock.withLock { (satisfied, expensive) }
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: Self.pathDidChange,
                    object: nil,
                    userInfo: [Self.isSatisfiedKey: settled, Self.isExpensiveKey: isExpensive],
                )
            }
        }
    }
}
