import Foundation
#if os(macOS) || targetEnvironment(macCatalyst)
    import notify
#endif

/// Persists the imported `.vtrpsc` relay config (0600, protected until first unlock on iOS) and syncs changes to the helper.
enum RelayConfigurationStore {
    static let didChange = Notification.Name("\(AppEdition.identifierPrefix).relayConfigurationDidChange")

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: RelayConfiguration??
    /// Whoever asked before the first unlock was told of no relay.
    private nonisolated(unsafe) static var hasFailedToRead = false

    static var current: RelayConfiguration? {
        lock.withLock {
            if let cache {
                return cache
            }
            let loaded: RelayConfiguration?
            do {
                let data = try Data(contentsOf: fileURL)
                loaded = try? RelayConfiguration(data: data)
            } catch CocoaError.fileReadNoSuchFile {
                loaded = nil
            } catch {
                hasFailedToRead = true
                return nil
            }
            cache = .some(loaded)
            return loaded
        }
    }

    /// Announces a relay that could not be read earlier (`PairedRemoteHostStore.recheck`).
    static func recheck() {
        guard current != nil else { return }
        let isLate = lock.withLock {
            defer { hasFailedToRead = false }
            return hasFailedToRead
        }
        if isLate {
            notify()
        }
    }

    /// What the helper should report when it uses the same relay; empty
    /// for none.
    static var fingerprint: String {
        current?.fingerprint ?? ""
    }

    static func save(_ configuration: RelayConfiguration) throws {
        let url = fileURL
        try lock.withLock {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            #if os(macOS) || targetEnvironment(macCatalyst)
                try configuration.encoded().write(to: url, options: .atomic)
            #else
                try configuration.encoded().write(
                    to: url,
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                )
            #endif
            chmod(url.path, 0o600)
            cache = .some(configuration)
        }
        AppLog.info(.transport, "relay is now \(configuration.name) at \(configuration.endpointDescription)")
        notify()
    }

    static func remove() {
        lock.withLock {
            try? FileManager.default.removeItem(at: fileURL)
            cache = .some(nil)
        }
        AppLog.info(.transport, "relay removed")
        notify()
    }

    /// Reloads on CLI changes; ignores posts whose file content did not change since notifications are unauthenticated.
    static func observeExternalChanges() {
        #if os(macOS) || targetEnvironment(macCatalyst)
            var token: Int32 = 0
            notify_register_dispatch(RelayConfiguration.storeChangedNotification, &token, .main) { _ in
                let before = fingerprint
                lock.withLock { cache = nil }
                guard fingerprint != before else { return }
                AppLog.info(.transport, "relay configuration changed outside the app")
                notify()
            }
        #endif
    }

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if os(macOS) || targetEnvironment(macCatalyst)
            return base.appendingPathComponent(RelayConfiguration.macStoreSubpath)
        #else
            return base.appendingPathComponent("Relay.vtrpsc")
        #endif
    }

    private static func notify() {
        Task { @MainActor in
            NotificationCenter.default.post(name: didChange, object: nil)
            await RemoteHostDirectory.shared.refreshRelay(force: true)
            await RelayConfigurationSync.sync()
        }
    }
}

/// Brings this device's helper to the relay the app has.
@MainActor
enum RelayConfigurationSync {
    private static var isSending = false

    /// Asks for the helper's status and sends the configuration when it
    /// reports another one. A helper that is not running reports none at
    /// all and is left alone; it reads its own copy when it starts, and
    /// the next status after that settles it.
    static func sync() async {
        reconcile(with: await RemoteAccessControl.status())
    }

    /// The same, from a status already in hand.
    static func reconcile(with status: RemoteAccessStatus) {
        guard let reported = status.relayFingerprint, !isSending,
              reported != RelayConfigurationStore.fingerprint
        else { return }
        isSending = true
        Task {
            let data = RelayConfigurationStore.current?.encoded()
            _ = await RemoteAccessControl.setRelay(data)
            isSending = false
        }
    }
}
