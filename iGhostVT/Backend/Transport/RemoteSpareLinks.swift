import Foundation
import Network
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif
@preconcurrency import XPC

/// One spare connection per remote host a tab uses (`RemoteDaemonLink.makeSpare`):
/// through TLS and the hello before a new tab, a reattach or the session
/// list needs one, so they skip those round trips. A tab's transport takes
/// it (`take`) and another is dialled; the session list borrows it
/// (`borrow`).
///
/// A spare costs the host a connection and its daemon a peer, and the
/// device a ping every few seconds: one is kept only while the app is
/// active, outside Low Power Mode, on a network that is neither expensive
/// nor constrained, for a host a tab used within `useGrace` and whose hello
/// said it takes spares — 1.7.0 (462) does not, and would show one as a
/// device connected. A spare that fails is dialled again after
/// `retryDelay`, doubling to `maximumRetryDelay`.
enum RemoteSpareLinks {
    private final class Spare {
        let link: RemoteDaemonLink
        let queue: DispatchQueue
        var isAnswered = false

        init(link: RemoteDaemonLink, queue: DispatchQueue) {
            self.link = link
            self.queue = queue
        }
    }

    /// Everything below is confined to `queue`.
    private static let queue = DispatchQueue(label: "\(AppEdition.identifierPrefix).remote.spares", qos: .utility)
    private nonisolated(unsafe) static var spares: [String: Spare] = [:]
    private nonisolated(unsafe) static var users: [String: Int] = [:]
    private nonisolated(unsafe) static var lastUsed: [String: Date] = [:]
    /// Hosts whose last hello answer said they take spares.
    private nonisolated(unsafe) static var takers: Set<String> = []
    /// The last delay before dialling a failed spare again, and the timer
    /// while one runs.
    private nonisolated(unsafe) static var retries: [String: (delay: TimeInterval, timer: Int?)] = [:]
    private nonisolated(unsafe) static var lastTimer = 0
    /// Until the app says so (`startWatching`).
    private nonisolated(unsafe) static var isActive = false
    private nonisolated(unsafe) static var isLowPowerMode = false
    /// Until the monitor's first report the path counts as frugal.
    private nonisolated(unsafe) static var isPathFrugal = true
    private nonisolated(unsafe) static var pathSignature: String?
    private nonisolated(unsafe) static var isWatching = false
    private nonisolated(unsafe) static var pathMonitor: NWPathMonitor?

    static let retryDelay: TimeInterval = 5
    static let maximumRetryDelay: TimeInterval = 60
    /// How long a borrowed spare has to answer before the request goes
    /// over a link of its own as well.
    static let borrowLimit: TimeInterval = 2
    /// Between the network changing and the next dial, for it to settle.
    private static let settleDelay: TimeInterval = 1
    /// Settable for tests, as is `watchesSystem`: off, they set the
    /// app's, power's and network's conditions themselves.
    nonisolated(unsafe) static var useGrace: TimeInterval = 60
    nonisolated(unsafe) static var watchesSystem = true

    // MARK: - What tabs and the session list ask

    /// A tab's transport to `hostID` exists; it calls `release` once gone.
    static func use(hostID: String) {
        queue.async {
            startWatching()
            users[hostID, default: 0] += 1
            reconsider(hostID)
        }
    }

    static func release(hostID: String) {
        queue.async {
            users[hostID, default: 1] -= 1
            guard users[hostID] == 0 else { return }
            users[hostID] = nil
            lastUsed[hostID] = Date()
            queue.asyncAfter(deadline: .now() + useGrace + 0.1) {
                reconsider(hostID)
            }
        }
    }

    /// The host's answered spare, now the caller's to activate on `queue`,
    /// the link's; another is dialled.
    static func take(hostID: String) -> (link: RemoteDaemonLink, queue: DispatchQueue)? {
        queue.sync {
            guard let spare = spares[hostID], spare.isAnswered else { return nil }
            spares[hostID] = nil
            queue.async {
                reconsider(hostID)
            }
            return (spare.link, spare.queue)
        }
    }

    /// The host's answered spare, left in place: for a request that needs
    /// no hello of its own.
    static func borrow(hostID: String) -> RemoteDaemonLink? {
        queue.sync {
            guard let spare = spares[hostID], spare.isAnswered else { return nil }
            return spare.link
        }
    }

    /// A borrowed spare that did not answer in `borrowLimit`: another is
    /// dialled in its place, unless a tab has it by now.
    static func discard(_ link: RemoteDaemonLink, hostID: String) {
        queue.async {
            guard spares[hostID]?.link === link else { return }
            drop(hostID)
            reconsider(hostID)
        }
    }

    /// A hello's answer from `hostID`, over any link.
    static func noteHello(_ answer: xpc_object_t, fromHostID hostID: String) {
        guard XPCWire.replyCode(of: answer) == .success else { return }
        let takesSpares = xpc_dictionary_get_bool(answer, iGhostVTWireKey.spare)
        queue.async {
            guard takers.contains(hostID) != takesSpares else { return }
            if takesSpares {
                takers.insert(hostID)
            } else {
                takers.remove(hostID)
            }
            reconsider(hostID)
        }
    }

    // MARK: - Conditions

    static func setActive(_ active: Bool) {
        queue.async {
            isActive = active
            reconsiderAll()
        }
    }

    static func setLowPowerMode(_ enabled: Bool) {
        queue.async {
            isLowPowerMode = enabled
            reconsiderAll()
        }
    }

    /// The device's network: spares on the one before are dropped, and
    /// dialled again over this one if it is cheap.
    static func setPath(isSatisfied: Bool, isFrugal: Bool, signature: String) {
        queue.async {
            let moved = pathSignature != nil && pathSignature != signature
            pathSignature = signature
            isPathFrugal = !isSatisfied || isFrugal
            guard moved else {
                reconsiderAll()
                return
            }
            for hostID in Array(spares.keys) {
                drop(hostID)
            }
            retries.removeAll()
            queue.asyncAfter(deadline: .now() + settleDelay) {
                reconsiderAll()
            }
        }
    }

    /// Hosts were paired or forgotten.
    private static func pairingsChanged() {
        for (hostID, spare) in spares where !spare.link.isHostStillPaired {
            drop(hostID)
        }
        reconsiderAll()
    }

    /// The relay was imported, replaced or removed: what went through the
    /// one before is dialled again.
    private static func relayChanged() {
        for hostID in Array(spares.keys) {
            drop(hostID)
        }
        retries.removeAll()
        reconsiderAll()
    }

    /// For tests: the spares, answered or not, by host.
    static var spareCount: Int {
        queue.sync { spares.count }
    }

    static func isAnswered(hostID: String) -> Bool {
        queue.sync { spares[hostID]?.isAnswered == true }
    }

    // MARK: - Keeping one

    private static func isWanted(_ hostID: String) -> Bool {
        guard isActive, !isLowPowerMode, !isPathFrugal, takers.contains(hostID) else { return false }
        if users[hostID, default: 0] > 0 {
            return true
        }
        return lastUsed[hostID].map { Date().timeIntervalSince($0) < useGrace } ?? false
    }

    private static func reconsiderAll() {
        for hostID in Set(spares.keys).union(users.keys).union(lastUsed.keys) {
            reconsider(hostID)
        }
    }

    private static func reconsider(_ hostID: String) {
        guard isWanted(hostID) else {
            drop(hostID)
            retries[hostID] = nil
            // A host no longer in use is asked again, by the next tab's
            // hello, whether it takes spares.
            if users[hostID] == nil, let used = lastUsed[hostID], Date().timeIntervalSince(used) >= useGrace {
                lastUsed[hostID] = nil
                takers.remove(hostID)
            }
            return
        }
        guard spares[hostID] == nil, retries[hostID]?.timer == nil else { return }
        dial(hostID)
    }

    private static func dial(_ hostID: String) {
        let linkQueue = DispatchQueue(
            label: "\(AppEdition.identifierPrefix).client.xpc",
            qos: .userInitiated,
            autoreleaseFrequency: .workItem,
        )
        let changed: @Sendable (RemoteDaemonLink, Bool) -> Void = { link, isAnswered in
            queue.async {
                guard let spare = spares[hostID], spare.link === link else { return }
                if isAnswered {
                    spare.isAnswered = true
                    retries[hostID] = nil
                    return
                }
                spares[hostID] = nil
                scheduleRetry(hostID)
            }
        }
        guard let link = RemoteDaemonLink.makeSpare(hostID: hostID, queue: linkQueue, onChange: changed) else { return }
        AppLog.info(.transport, "remote host \(hostID): dialling a spare connection")
        spares[hostID] = Spare(link: link, queue: linkQueue)
    }

    private static func scheduleRetry(_ hostID: String) {
        let delay = retries[hostID].map { min($0.delay * 2, maximumRetryDelay) } ?? retryDelay
        lastTimer += 1
        let timer = lastTimer
        retries[hostID] = (delay, timer)
        queue.asyncAfter(deadline: .now() + delay) {
            guard retries[hostID]?.timer == timer else { return }
            retries[hostID]?.timer = nil
            reconsider(hostID)
        }
    }

    private static func drop(_ hostID: String) {
        guard let spare = spares.removeValue(forKey: hostID) else { return }
        AppLog.info(.transport, "remote host \(hostID): spare connection dropped")
        spare.link.cancel()
    }

    // MARK: - Watching the app, power and network

    private static func startWatching() {
        guard !isWatching else { return }
        isWatching = true
        let center = NotificationCenter.default
        for (name, changed) in [
            (PairedRemoteHostStore.didChange, pairingsChanged),
            (RelayConfigurationStore.didChange, relayChanged),
        ] {
            center.addObserver(forName: name, object: nil, queue: nil) { _ in
                queue.async(execute: changed)
            }
        }
        guard watchesSystem else { return }
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        #if canImport(UIKit)
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: nil,
            ) { _ in setActive(true) }
            center.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: nil,
            ) { _ in setActive(false) }
            DispatchQueue.main.async {
                setActive(UIApplication.shared.applicationState == .active)
            }
        #elseif canImport(AppKit)
            center.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: nil,
            ) { _ in setActive(true) }
            center.addObserver(
                forName: NSApplication.willResignActiveNotification,
                object: nil,
                queue: nil,
            ) { _ in setActive(false) }
            DispatchQueue.main.async {
                setActive(NSApplication.shared.isActive)
            }
        #endif
        center.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil,
        ) { _ in setLowPowerMode(ProcessInfo.processInfo.isLowPowerModeEnabled) }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            setPath(
                isSatisfied: path.status == .satisfied,
                isFrugal: path.isExpensive || path.isConstrained,
                signature: path.availableInterfaces.map(\.name).joined(separator: ","),
            )
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
    }
}
