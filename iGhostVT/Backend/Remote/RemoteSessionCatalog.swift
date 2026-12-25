import Combine
import Foundation

/// Caches each paired device's open sessions for the new-tab menu, refreshing while active.
@MainActor
final class RemoteSessionCatalog: ObservableObject {
    static let shared = RemoteSessionCatalog()

    @Published private(set) var sessions: [String: [XPCDaemonTransport.SessionSummary]] = [:]
    @Published private(set) var outcomes: [String: Outcome] = [:]
    /// Brief grace window at launch, and on coming back after a while, while Bonjour and relay discovery complete.
    @Published private(set) var isSettling = true

    struct Outcome: Equatable {
        var answered: Bool
        var at: Date
    }

    enum Listing: Equatable {
        case listed([XPCDaemonTransport.SessionSummary])
        case loading
        case notResponding
        case unreachable
    }

    func listing(of hostID: String) -> Listing {
        let directory = RemoteHostDirectory.shared
        let reachable = directory.paired.first { $0.id == hostID }.map(directory.isReachable) ?? false
        if outcomes[hostID]?.answered == true, reachable || isSettling {
            return .listed(sessions[hostID] ?? [])
        }
        if isSettling {
            return .loading
        }
        guard reachable else { return .unreachable }
        // Not `.loading` whenever it is asked again: a list on screen would
        // change its mind about a device that is off at every poll.
        return outcomes[hostID] == nil ? .loading : .notResponding
    }

    static func statusText(_ listing: Listing) -> String? {
        switch listing {
        case .listed:
            nil
        case .loading:
            String(localized: "Connecting…")
        case .notResponding:
            String(
                localized: "Not Responding",
                comment: "Menu row: a paired device was found but did not answer with its terminals"
            )
        case .unreachable:
            String(
                localized: "Not Reachable",
                comment: "Menu subtitle: a paired device neither the local network nor the relay can find"
            )
        }
    }

    func hasSettled(_ hostID: String, since date: Date) -> Bool {
        // Use `<` only: SDK 27.2 back-deploys `Date >=`/`<=` to symbols absent on older betas.
        if let outcome = outcomes[hostID], !(outcome.at < date), asking[hostID] == nil {
            return true
        }
        return listing(of: hostID) == .unreachable
    }

    private var settleTimer: Task<Void, Never>?
    private static let settleDelay: UInt64 = 8_000_000_000

    private var poll: Task<Void, Never>?
    private var pausedAt: Date?
    private var observers: [NSObjectProtocol] = []
    private var subscriptions: Set<AnyCancellable> = []
    private static let interval: UInt64 = 30_000_000_000

    private init() {
        // A device the browser has just found is asked at once, rather
        // than at the next poll: the first one ran at launch, before
        // Bonjour had answered.
        RemoteHostDirectory.shared.$hosts
            .combineLatest(RemoteHostDirectory.shared.$paired, RemoteHostDirectory.shared.$relayHosts)
            // Sent ahead of the write, and `reachablePaired` reads all three back.
            .receive(on: DispatchQueue.main)
            .map { _, _, _ in RemoteHostDirectory.shared.reachablePaired.map(\.id) }
            .removeDuplicates()
            .dropFirst()
            .sink { _ in
                Task { @MainActor in await RemoteSessionCatalog.shared.refresh() }
            }
            .store(in: &subscriptions)
        // Rebuild Mac menu bar so deferred menus re-query updated sessions.
        $sessions
            .map { _ in () }
            .merge(with: RemoteHostDirectory.shared.$hosts.map { _ in () })
            .merge(with: RemoteHostDirectory.shared.$paired.map { _ in () })
            .merge(with: $outcomes.map { _ in () })
            .merge(with: $isSettling.map { _ in () })
            .merge(with: RecentDirectoryStore.shared.$remoteEntries.map { _ in () })
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { _ in
                AppWindows.rebuildMenus()
            }
            .store(in: &subscriptions)
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AppActivity.didBecomeActive,
            object: nil,
            queue: .main,
        ) { _ in
            MainActor.assumeIsolated { RemoteSessionCatalog.shared.resume() }
        })
        observers.append(center.addObserver(
            forName: AppActivity.willResignActive,
            object: nil,
            queue: .main,
        ) { _ in
            MainActor.assumeIsolated { RemoteSessionCatalog.shared.pause() }
        })
        observers.append(center.addObserver(
            forName: NetworkPathWatcher.pathDidChange,
            object: nil,
            queue: .main,
        ) { note in
            guard note.userInfo?[NetworkPathWatcher.isSatisfiedKey] as? Bool ?? true else { return }
            MainActor.assumeIsolated { RemoteSessionCatalog.shared.networkChanged() }
        })
        resume()
    }

    /// Asked before there was a network, or over another one, a device would
    /// stay out of reach until the next poll.
    private func networkChanged() {
        guard poll != nil else { return }
        Task {
            await RemoteHostDirectory.shared.refreshRelay(force: true)
            await refresh()
        }
    }

    private func resume() {
        guard poll == nil else { return }
        // Back within one poll, what is known of a device is as good as it was: one that is off stays Not Responding.
        let away = pausedAt.map { Date().timeIntervalSince($0) } ?? 0
        if isSettling || away > TimeInterval(Self.interval / NSEC_PER_SEC) {
            settle()
        }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: Self.interval)
            }
        }
    }

    private func settle() {
        isSettling = true
        settleTimer?.cancel()
        settleTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.settleDelay)
            guard !Task.isCancelled else { return }
            self?.isSettling = false
        }
    }

    private func pause() {
        poll?.cancel()
        poll = nil
        pausedAt = Date()
    }

    /// Asks every paired device worth offering, all at once.
    func refresh() async {
        // The relay's list says which hosts are there to ask at all.
        await RemoteHostDirectory.shared.refreshRelay()
        let hosts = RemoteHostDirectory.shared.reachablePaired
            .filter { RemoteHostDirectory.shared.mismatchedVersion(of: $0.id) == nil }
        await withTaskGroup(of: Void.self) { group in
            for host in hosts {
                group.addTask { await self.refresh(hostID: host.id) }
            }
        }
        // An unpaired device takes its list with it; one merely out of
        // sight keeps it for when it is back.
        let paired = Set(RemoteHostDirectory.shared.paired.map(\.id))
        for hostID in sessions.keys where !paired.contains(hostID) {
            sessions.removeValue(forKey: hostID)
        }
        for hostID in outcomes.keys where !paired.contains(hostID) {
            outcomes.removeValue(forKey: hostID)
        }
    }

    /// In-flight refreshes by host ID so concurrent callers coalesce.
    private var asking: [String: Task<Void, Never>] = [:]

    func refresh(hostID: String, freshness: TimeInterval = 0) async {
        if let ask = asking[hostID] {
            return await ask.value
        }
        if freshness > 0, let outcome = outcomes[hostID], outcome.answered,
           Date().timeIntervalSince(outcome.at) < freshness
        {
            return
        }
        let ask = Task { @MainActor in
            let rows = await Self.list(hostID: hostID)
            if let rows, sessions[hostID] != rows {
                sessions[hostID] = rows
            }
            // Clear before publishing `outcomes` so woken observers see the request as finished.
            asking[hostID] = nil
            outcomes[hostID] = Outcome(answered: rows != nil, at: Date())
        }
        asking[hostID] = ask
        await ask.value
    }

    private nonisolated static func list(hostID: String) async -> [XPCDaemonTransport.SessionSummary]? {
        await withCheckedContinuation { continuation in
            XPCDaemonTransport.listSessions(at: .remote(hostID: hostID)) { rows in
                continuation.resume(returning: rows)
            }
        }
    }
}

extension XPCDaemonTransport.SessionSummary: Identifiable {}
