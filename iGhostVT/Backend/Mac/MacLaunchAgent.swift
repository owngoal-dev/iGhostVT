//
//  MacLaunchAgent.swift
//  iGhostVT
//

import Combine
import Foundation

#if targetEnvironment(macCatalyst)
    import CryptoKit
    import notify
    import ServiceManagement
#endif

/// Manages `SMAppService` registration for the bundled macOS LaunchAgent; reports `.notApplicable` on iOS.
@MainActor
final class MacLaunchAgent: ObservableObject {
    static let shared = MacLaunchAgent()

    enum Status: Equatable {
        case notApplicable
        /// macOS 12 (`SMAppService` unavailable); treated as ready so normal daemon errors surface.
        case unsupported
        case needsRelocation
        case notRegistered
        case needsApproval
        case rebinding
        case enabled
        case brokenInstallation
        case failed(String)
    }

    @Published private(set) var status: Status

    static let downloadPageURL = URL(string: "https://github.com/owngoal-dev/iGhostVT/releases")!

    var isReady: Bool {
        switch status {
        case .notApplicable, .unsupported, .enabled: true
        case .needsRelocation, .notRegistered, .needsApproval, .rebinding, .brokenInstallation, .failed: false
        }
    }

    /// Guards against `refresh()` overwriting `.rebinding` or starting a second rebind.
    private var rebindTask: Task<Void, Never>?

    private init() {
        #if targetEnvironment(macCatalyst)
            status = .unsupported
            refresh()
            // Register on launch to bootstrap/catch helper binary updates without overriding user-disabled Login Items.
            if status == .enabled || status == .notRegistered {
                activate()
            }
            watchForInstalledUpdate()
        #else
            status = .notApplicable
        #endif
    }

    #if targetEnvironment(macCatalyst)

        /// Matches the plist staged by `Scripts/package-mac.sh` into `Contents/Library/LaunchAgents`.
        private static let plistName = "wiki.qaq.ighostvtd.plist"

        /// Observes current state without registering (safe for `sceneDidBecomeActive`).
        func refresh() {
            guard #available(macCatalyst 16.0, *) else {
                status = .unsupported
                return
            }
            guard rebindTask == nil else { return }
            guard Self.isInApplications else {
                status = .needsRelocation
                return
            }
            let service = SMAppService.agent(plistName: Self.plistName)
            switch service.status {
            case .enabled:
                status = .enabled
            case .requiresApproval:
                status = .needsApproval
            case .notRegistered:
                status = .notRegistered
            case .notFound:
                // `launchctl bootout` leaves BTM returning `.notFound` even when the bundled plist exists.
                status = Self.bundledHelperIsPresent ? .notRegistered : .brokenInstallation
            @unknown default:
                status = .needsApproval
            }
        }

        /// Registers the bundled agent, rebinding whenever the helper binary digest changed (BTM pins ad-hoc binaries via launch constraints).
        func activate() {
            guard #available(macCatalyst 16.0, *) else { return }
            guard rebindTask == nil else { return }
            guard Self.isInApplications else {
                status = .needsRelocation
                return
            }
            let service = SMAppService.agent(plistName: Self.plistName)
            let digest = Self.helperDigest
            if service.status != .notRegistered, digest != Self.registeredHelperDigest {
                status = .rebinding
                let holdsRegistration = service.status == .enabled
                rebindTask = Task {
                    if holdsRegistration, await Self.helperKeptItsSessions() {
                        rebindTask = nil
                        status = .enabled
                        return
                    }
                    await rebind(service, helperDigest: digest)
                }
                return
            }
            register(service, helperDigest: digest)
        }

        private static let rebindRounds = 3

        /// Wait past launchd's 10s throttled LWCR-repair spawn (plus 2s margin) before retrying; retrying earlier cancels the repair.
        private static let repairWindow: TimeInterval = 12

        /// Rebinds an updated ad-hoc helper across BTM's stale launch constraint and verifies the new helper answers over XPC.
        @available(macCatalyst 16.0, *)
        private func rebind(_ service: SMAppService, helperDigest digest: String?) async {
            defer { rebindTask = nil }
            var registeredAt: Date?
            for round in 1 ... Self.rebindRounds {
                if let registeredAt {
                    let remaining = Self.repairWindow - Date().timeIntervalSince(registeredAt)
                    if remaining > 0 {
                        AppLog.info(
                            .app,
                            "launch agent: waiting \(Int(remaining.rounded(.up))) s for launchd's repair of the item",
                        )
                        try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                    }
                }
                AppLog.info(
                    .app,
                    "launch agent: rebinding the helper, round \(round), status \(service.status.rawValue)",
                )
                do {
                    try await service.unregister()
                } catch {
                    AppLog.info(.app, "launch agent: unregister: \(error.localizedDescription)")
                }
                await Self.awaitUnregistered(service)
                registeredAt = Date()
                guard await Self.registerThroughSettling(service) else {
                    AppLog.warning(.app, "launch agent: register refused after unregister")
                    continue
                }
                if service.status == .requiresApproval {
                    Self.registeredHelperDigest = digest
                    status = .needsApproval
                    return
                }
                if await Self.helperAnswers() {
                    Self.registeredHelperDigest = digest
                    status = .enabled
                    AppLog.info(.app, "launch agent: helper answered after rebind")
                    return
                }
                AppLog.warning(
                    .app,
                    "launch agent: helper did not answer after rebind, status \(service.status.rawValue)",
                )
            }
            status = .failed(Self.registrationFailure)
        }

        @available(macCatalyst 16.0, *)
        private static func awaitUnregistered(_ service: SMAppService) async {
            for _ in 0 ..< 20 {
                if service.status == .notRegistered || service.status == .notFound {
                    return
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }

        /// Retries `register()` through BTM's post-unregister settling window (up to 6s).
        @available(macCatalyst 16.0, *)
        private static func registerThroughSettling(_ service: SMAppService) async -> Bool {
            for _ in 0 ..< 12 {
                do {
                    try service.register()
                    return true
                } catch {
                    if service.status == .enabled || service.status == .requiresApproval {
                        return true
                    }
                    AppLog.info(.app, "launch agent: register: \(error.localizedDescription)")
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            return false
        }

        private static func helperAnswers() async -> Bool {
            await heldSessionCount(timeout: 6) != nil
        }

        private static func heldSessionCount(timeout: TimeInterval) async -> Int? {
            await withCheckedContinuation { continuation in
                XPCDaemonTransport.listSessions(timeout: timeout) { rows in
                    continuation.resume(returning: rows?.count)
                }
            }
        }

        private static let reloadRounds = 3
        private static let busyHelperPatience: TimeInterval = 15

        private static func helperKeptItsSessions() async -> Bool {
            guard let held = await heldSessionCount(timeout: 3), held > 0 else { return false }
            var hasReloaded = false
            for _ in 0 ..< reloadRounds {
                switch await reloadOnceHelperIsFree() {
                case .notNeeded:
                    guard let kept = await heldSessionCount(timeout: 3), kept > 0 else {
                        AppLog.warning(
                            .app,
                            "launch agent: the helper runs the installed binaries with none of its \(held) session(s)"
                        )
                        return false
                    }
                    AppLog.info(
                        .app,
                        "launch agent: the helper \(hasReloaded ? "took" : "already runs") the installed binaries, \(kept) of \(held) session(s) kept",
                    )
                    return true
                case .underWay:
                    hasReloaded = true
                    guard await helperAnswers(within: 10) else {
                        AppLog.warning(
                            .app,
                            "launch agent: the helper did not answer after taking the installed binaries"
                        )
                        return false
                    }
                case .busy, nil:
                    AppLog.info(
                        .app,
                        "launch agent: the helper cannot take the installed binaries in place, \(held) session(s) end"
                    )
                    return false
                }
            }
            AppLog.warning(
                .app,
                "launch agent: the helper still does not run the installed binaries, \(held) session(s) end"
            )
            return false
        }

        private static func reloadOnceHelperIsFree() async -> XPCDaemonTransport.HelperReload? {
            let deadline = Date().addingTimeInterval(busyHelperPatience)
            while true {
                let reload = await XPCDaemonTransport.reloadHelpers()
                guard reload == .busy, Date() < deadline else { return reload }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }

        private static func helperAnswers(within seconds: TimeInterval) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if await heldSessionCount(timeout: 3) != nil {
                    return true
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            return false
        }

        private static var registrationFailure: String {
            String(
                localized: "Unable to turn on Terminal Helper. Try again.",
                comment: "Mac agent error when registering the LaunchAgent fails",
            )
        }

        func openLoginItemsSettings() {
            guard #available(macCatalyst 16.0, *) else { return }
            SMAppService.openSystemSettingsLoginItems()
        }

        /// Moves the original (un-translocated) bundle to Applications, strips quarantine, and relaunches.
        func moveToApplications() {
            let source = Self.originalBundleURL
            let folder = Self.applicationsFolder
            let destination = folder.appendingPathComponent(source.lastPathComponent)
            let fileManager = FileManager.default
            // Already in Applications but still quarantined/translocated: clear xattr in place without trashing it.
            if source.resolvingSymlinksInPath().path == destination.resolvingSymlinksInPath().path {
                Self.removeQuarantine(at: source)
                Self.relaunch(from: source)
                return
            }
            do {
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.trashItem(at: destination, resultingItemURL: nil)
                }
                do {
                    try fileManager.moveItem(at: source, to: destination)
                } catch {
                    try fileManager.copyItem(at: source, to: destination)
                    try? fileManager.trashItem(at: source, resultingItemURL: nil)
                }
                Self.removeQuarantine(at: destination)
            } catch {
                status = .failed(
                    String(
                        localized: "Unable to move iGhostVT to Applications. Move it there in Finder, then open it again.",
                        comment: "Mac agent error when moving the app bundle fails",
                    ),
                )
                return
            }
            Self.relaunch(from: destination)
        }

        private static var applicationsFolder: URL {
            let system = URL(fileURLWithPath: "/Applications", isDirectory: true)
            if FileManager.default.isWritableFile(atPath: system.path) {
                return system
            }
            let home = homeDirectory ?? NSHomeDirectory()
            return URL(fileURLWithPath: home, isDirectory: true)
                .appendingPathComponent("Applications", isDirectory: true)
        }

        /// Resolves Gatekeeper translocation via dlopen (`SecTranslocateCreateOriginalPathForURL` is absent from the Catalyst SDK).
        private static var originalBundleURL: URL {
            let bundle = Bundle.main.bundleURL
            typealias Original = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
            guard let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
                  let symbol = dlsym(security, "SecTranslocateCreateOriginalPathForURL")
            else { return bundle }
            let original = unsafeBitCast(symbol, to: Original.self)
            guard let url = original(bundle as CFURL, nil)?.takeRetainedValue() else { return bundle }
            return url as URL
        }

        private static func removeQuarantine(at url: URL) {
            let name = "com.apple.quarantine"
            removexattr(url.path, name, XATTR_NOFOLLOW)
            guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { return }
            for case let item as URL in items {
                removexattr(item.path, name, XATTR_NOFOLLOW)
            }
        }

        func quit() {
            AppTermination.terminate()
        }

        private static func relaunch(from url: URL) {
            guard let workspaceClass = NSClassFromString("NSWorkspace") as? NSObject.Type,
                  let workspace = workspaceClass
                  .perform(NSSelectorFromString("sharedWorkspace"))?
                  .takeUnretainedValue() as? NSObject,
                  let configurationClass = NSClassFromString("NSWorkspaceOpenConfiguration") as? NSObject.Type,
                  let configuration = configurationClass
                  .perform(NSSelectorFromString("configuration"))?
                  .takeUnretainedValue() as? NSObject
            else { return }
            configuration.setValue(true, forKey: "createsNewApplicationInstance")
            let selector = NSSelectorFromString("openApplicationAtURL:configuration:completionHandler:")
            guard workspace.responds(to: selector) else { return }
            typealias Open = @convention(c) (AnyObject, Selector, NSURL, AnyObject, AnyObject?) -> Void
            let open = unsafeBitCast(workspace.method(for: selector), to: Open.self)
            let completion: @convention(block) (AnyObject?, AnyObject?) -> Void = { _, _ in
                DispatchQueue.main.async { exit(0) }
            }
            open(workspace, selector, url as NSURL, configuration, unsafeBitCast(completion, to: AnyObject.self))
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(0) }
        }

        private var updateToken: Int32 = 0
        private var quitToken: Int32 = 0

        /// Listens for helper-installed updates: quit for helper-driven relaunch, or self-relaunch for older helpers.
        private func watchForInstalledUpdate() {
            notify_register_dispatch(iGhostVTProtocol.updateQuitNotification, &quitToken, .main) { _ in
                MainActor.assumeIsolated {
                    guard Self.prepareForUpdate() else { return }
                    AppLog.info(.app, "an update is in place; quitting for the helper to open it")
                    exit(0)
                }
            }
            notify_register_dispatch(iGhostVTProtocol.updateInstalledNotification, &updateToken, .main) { _ in
                MainActor.assumeIsolated {
                    guard Self.prepareForUpdate() else { return }
                    AppLog.info(.app, "an update is in place; relaunching into it")
                    Self.relaunch(from: Bundle.main.bundleURL)
                }
            }
        }

        private static func prepareForUpdate() -> Bool {
            // Unauthenticated notify: confirm the bundle on disk actually changed before exiting.
            guard isInApplications, bundleOnDiskIsAnotherBuild else { return false }
            UpdateNotice.shared.isRelaunching = true
            RemoteTabLedger.save(ShortcutBridge.tabManagers())
            // Flush defaults before `exit(0)` bypasses normal shutdown.
            CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            return true
        }

        private static var bundleOnDiskIsAnotherBuild: Bool {
            let plist = Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist")
            guard let onDisk = NSDictionary(contentsOf: plist) else { return false }
            let keys = ["CFBundleShortVersionString", "CFBundleVersion"]
            return keys.contains { key in
                (onDisk[key] as? String) != (Bundle.main.object(forInfoDictionaryKey: key) as? String)
            }
        }

        /// Helper binary SHA-256 (content, not version, catches re-signed local builds).
        private static var helperDigest: String? {
            let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ighostvtd")
            guard let data = try? Data(contentsOf: helper, options: .mappedIfSafe) else { return nil }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        private static var bundledHelperIsPresent: Bool {
            let root = Bundle.main.bundleURL
            let plist = root.appendingPathComponent("Contents/Library/LaunchAgents/\(plistName)")
            return FileManager.default.isReadableFile(atPath: plist.path) && helperDigest != nil
        }

        private static let registeredHelperDigestKey = "MacLaunchAgent.registeredHelperDigest"
        private static var registeredHelperDigest: String? {
            get { UserDefaults.standard.string(forKey: registeredHelperDigestKey) }
            set { UserDefaults.standard.set(newValue, forKey: registeredHelperDigestKey) }
        }

        @available(macCatalyst 16.0, *)
        private func register(_ service: SMAppService, helperDigest: String?) {
            do {
                try service.register()
            } catch {
                if service.status != .requiresApproval, service.status != .enabled {
                    AppLog.warning(.app, "launch agent: register: \(error.localizedDescription)")
                    status = .failed(Self.registrationFailure)
                    return
                }
            }
            Self.registeredHelperDigest = helperDigest
            switch service.status {
            case .enabled: status = .enabled
            default: status = .needsApproval
            }
        }

        private static var isInApplications: Bool {
            let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
            if path.hasPrefix("/Applications/") {
                return true
            }
            guard let home = Self.homeDirectory else { return false }
            return path.hasPrefix("\(home)/Applications/")
        }

        /// Uses `getpwuid` since `homeDirectoryForCurrentUser` is unavailable on Catalyst and `NSHomeDirectory()` may point at a container.
        private static var homeDirectory: String? {
            guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else {
                return nil
            }
            return URL(fileURLWithPath: String(cString: directory))
                .resolvingSymlinksInPath().path
        }

    #else

        func refresh() {}
        func activate() {}
        func openLoginItemsSettings() {}
        func moveToApplications() {}
        func quit() {}

    #endif
}
