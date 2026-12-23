#if os(macOS)
    import CryptoKit
    import Darwin
    import Dispatch
    import Foundation
    import notify
    import Security
#endif

/// Self-updater for Mac installs in `/Applications` (`iGhostVTOperation.hostUpdate`), running off the control queue.
/// Verifies SHA-256, version/build, notarization, and matching Developer ID Team ID across app and helpers before atomic swap.
final class MacUpdater: @unchecked Sendable {
    struct Snapshot {
        var state: HostUpdateState
        var installedVersion: String
        var latestVersion: String?
        var progress: Double?
        var message: String?
    }

    #if !os(macOS)
        private var didReject = false

        var isBusy: Bool {
            false
        }

        var updatesItself: Bool? {
            false
        }

        func settles(withinSeconds _: Int) -> Bool {
            true
        }

        func request(check: Bool, install: Bool, cancel _: Bool) -> Snapshot {
            if install || check {
                didReject = true
            }
            return didReject
                ? Snapshot(
                    state: .unsupported,
                    installedVersion: "0",
                    message: "A device updates iGhostVT through its package manager.",
                )
                : Snapshot(state: .idle, installedVersion: "0")
        }
    #else
        private let lock = NSLock()
        private var snapshot: Snapshot
        private let queue = DispatchQueue(label: "wiki.qaq.ighostvt.io.update", qos: .utility)
        private var knownUpdatesItself: Bool?

        static let destination = "/Applications/iGhostVT.app"
        private static let bundleIdentifier = "wiki.qaq.iGhostVT"
        private static let appExecutable = "Contents/MacOS/iGhostVT"
        private static let incomingPrefix = ".iGhostVT.app.update-"
        /// Every helper in `Contents/MacOS` is verified individually against the team ID.
        private static let helperExecutables = [
            "ighostvtd",
            "ighostvtd-io",
            "ighostvtd-remote",
            "ighostvt-mcp",
            "ighostvt-cli"
        ]
        private static let latestReleaseURL = URL(string: "https://api.github.com/repos/owngoal-dev/iGhostVT/releases/latest")!
        private static let quitTimeout: TimeInterval = 20
        private static let lateQuitTimeout: TimeInterval = 60

        private struct Release: Decodable {
            let tagName: String
            let assets: [Asset]

            var version: String {
                tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName
            }

            var asset: Asset? {
                assets.first { $0.name == "iGhostVT-\(version)-macos-notarized.zip" }
            }

            enum CodingKeys: String, CodingKey {
                case tagName = "tag_name"
                case assets
            }
        }

        private struct Asset: Decodable {
            let name: String
            let url: URL
            let digest: String?

            var sha256: String? {
                guard let digest, digest.hasPrefix("sha256:") else { return nil }
                return digest.dropFirst("sha256:".count).lowercased()
            }

            enum CodingKeys: String, CodingKey {
                case name
                case url = "browser_download_url"
                case digest
            }
        }

        private var release: Release?
        private var installAfterCheck = false
        private var isCancelled = false
        private var download: URLSessionDownloadTask?

        private struct Failure: Error {
            let message: String
            init(_ message: String) {
                self.message = message
            }
        }

        private struct Cancelled: Error {}

        init() {
            snapshot = Snapshot(state: .idle, installedVersion: Self.installedVersion ?? "0")
            queue.async {
                Self.sweepLeftovers()
                let updates = (try? Self.installedTeam().get()) != nil
                self.lock.withLock { self.knownUpdatesItself = updates }
            }
        }

        /// Blocks idle `shutdown` while a check/download/swap is in progress.
        var isBusy: Bool {
            lock.withLock { snapshot.state.isBusy }
        }

        /// Nil until startup finishes inspecting the installed bundle's signature.
        var updatesItself: Bool? {
            lock.withLock { knownUpdatesItself }
        }

        func settles(withinSeconds seconds: Int) -> Bool {
            let settled = DispatchSemaphore(value: 0)
            queue.async { settled.signal() }
            return settled.wait(timeout: .now() + .seconds(seconds)) == .success
        }

        func request(check: Bool, install: Bool, cancel: Bool) -> Snapshot {
            lock.withLock {
                if cancel {
                    if snapshot.state.isBusy, snapshot.state != .installing {
                        isCancelled = true
                        installAfterCheck = false
                        download?.cancel()
                    }
                    return snapshot
                }
                if snapshot.state == .checking, install {
                    installAfterCheck = true
                    return snapshot
                }
                guard !snapshot.state.isBusy, snapshot.state != .installed else { return snapshot }
                if install, snapshot.state == .available, let release {
                    begin(.downloading, latest: release.version)
                    queue.async { self.install(release) }
                } else if install || check {
                    begin(.checking, latest: snapshot.latestVersion)
                    installAfterCheck = install
                    queue.async { self.check() }
                }
                return snapshot
            }
        }

        private func begin(_ state: HostUpdateState, latest: String?) {
            snapshot.state = state
            snapshot.latestVersion = latest
            snapshot.progress = state == .downloading ? 0 : nil
            snapshot.message = nil
            isCancelled = false
        }

        private func set(
            _ state: HostUpdateState,
            latest: String? = nil,
            progress: Double? = nil,
            message: String? = nil
        ) {
            lock.withLock {
                snapshot.state = state
                if let latest {
                    snapshot.latestVersion = latest
                }
                snapshot.progress = progress
                snapshot.message = message
            }
            if let message {
                DaemonFileLog.log("update: \(state.rawValue): \(message)")
            } else {
                DaemonFileLog.log("update: \(state.rawValue)\(latest.map { " \($0)" } ?? "")")
            }
        }

        private func checkCancelled() throws {
            if lock.withLock({ isCancelled }) {
                throw Cancelled()
            }
        }

        // MARK: - The installed copy

        /// The bundle this program was started from, whatever is there now: `currentExecutablePath` would
        /// follow the old copy when another is installed over it by hand.
        static var bundlePath: String? {
            var size = UInt32(MAXPATHLEN)
            var raw = [CChar](repeating: 0, count: Int(size))
            guard _NSGetExecutablePath(&raw, &size) == 0,
                  let resolved = RuntimeEnvironment.canonicalPath(String(cString: raw))
            else { return nil }
            let bundle = URL(fileURLWithPath: resolved)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            return bundle.pathExtension == "app" ? bundle.path : nil
        }

        private static var installedVersion: String? {
            guard let bundlePath,
                  let info = NSDictionary(contentsOfFile: bundlePath + "/Contents/Info.plist") as? [String: Any]
            else { return nil }
            return ReleaseVersion(info: info)?.id
        }

        private static func installedTeam() -> Result<String, Failure> {
            guard let bundle = bundlePath, bundle == destination else {
                return .failure(Failure("iGhostVT updates itself only when it is in the Applications folder."))
            }
            var status = stat()
            guard lstat(bundle, &status) == 0, status.st_uid == getuid(),
                  access("/Applications", W_OK) == 0, access(bundle, W_OK) == 0
            else {
                return .failure(Failure("This copy of iGhostVT was installed by an administrator, so it cannot replace itself. Install the update the same way."))
            }
            guard let team = teamIdentifier(of: bundle) else {
                return .failure(Failure("This copy of iGhostVT has no Developer ID signature, so it does not update itself. Download the update from GitHub."))
            }
            return .success(team)
        }

        private static func teamIdentifier(of path: String) -> String? {
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
                  let code
            else { return nil }
            var information: CFDictionary?
            guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
                  let information = information as? [String: Any]
            else { return nil }
            return information[kSecCodeInfoTeamIdentifier as String] as? String
        }

        /// Sweeps interrupted-update bundles owned by this user so LaunchServices does not register stray copies.
        private static func sweepLeftovers() {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: "/Applications") else { return }
            for name in names where name.hasPrefix(incomingPrefix) {
                let path = "/Applications/" + name
                var status = stat()
                guard lstat(path, &status) == 0, status.st_uid == getuid() else { continue }
                do {
                    try FileManager.default.removeItem(atPath: path)
                    DaemonFileLog.log("update: removed \(path), left by an earlier install")
                } catch {
                    DaemonFileLog.log("update: could not remove \(path): \(error.localizedDescription)")
                }
            }
        }

        // MARK: - Check

        private func check() {
            if case let .failure(failure) = Self.installedTeam() {
                return set(.unsupported, message: failure.message)
            }
            let found: Release
            do {
                found = try Self.latestRelease()
                try checkCancelled()
            } catch is Cancelled {
                return settleCancelled(latest: nil)
            } catch let failure as Failure {
                return set(.failed, message: failure.message)
            } catch {
                return set(.failed, message: error.localizedDescription)
            }
            let installed = Self.installedVersion ?? "0"
            lock.withLock { snapshot.installedVersion = installed }
            guard ReleaseVersion.isVersion(found.version, newerThan: installed) else {
                lock.withLock { release = nil }
                return set(.upToDate, latest: found.version)
            }
            guard found.asset?.sha256 != nil else {
                lock.withLock { release = nil }
                return set(
                    .failed,
                    latest: found.version,
                    message: "iGhostVT \(found.version) is out, but its notarized Mac download is not ready yet. Try again in a few minutes."
                )
            }
            let thenInstall = lock.withLock { () -> Bool in
                release = found
                defer { installAfterCheck = false }
                return installAfterCheck
            }
            if thenInstall {
                set(.downloading, latest: found.version, progress: 0)
                install(found)
            } else {
                set(.available, latest: found.version)
            }
        }

        private static func latestRelease() throws -> Release {
            var source = latestReleaseURL
            if let feed = ProcessInfo.processInfo.environment["IGHOSTVT_UPDATE_FEED"], !feed.isEmpty {
                guard let url = URL(string: feed), isAllowedSource(url) else {
                    throw Failure("IGHOSTVT_UPDATE_FEED is not an https or file URL.")
                }
                source = url
            }
            var request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            let (data, response) = try Self.load(request)
            let http = response as? HTTPURLResponse
            switch http?.statusCode ?? (source.isFileURL ? 200 : 0) {
            case 200:
                guard let release = try? JSONDecoder().decode(Release.self, from: data) else {
                    throw Failure("GitHub's answer about the latest release could not be read.")
                }
                guard release.asset.map({ isAllowedSource($0.url) }) ?? true else {
                    throw Failure("The release's download is not an https or file URL.")
                }
                return release
            case 403 where http?.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0", 429:
                throw Failure("GitHub is limiting requests from this network. Try again later.")
            case let status:
                throw Failure("GitHub answered with an unexpected response (\(status)).")
            }
        }

        private static func isAllowedSource(_ url: URL) -> Bool {
            url.scheme == "https" || url.isFileURL
        }

        private static func load(_ request: URLRequest) throws -> (Data, URLResponse?) {
            let done = DispatchSemaphore(value: 0)
            let box = ResultBox<(Data, URLResponse?)>()
            URLSession.shared.dataTask(with: request) { data, response, error in
                if let error {
                    box.result = .failure(error)
                } else {
                    box.result = .success((data ?? Data(), response))
                }
                done.signal()
            }.resume()
            done.wait()
            return try box.result?.get() ?? { throw Failure("No answer.") }()
        }

        // MARK: - Install

        private func install(_ release: Release) {
            let staging = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("ighostvt-update-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            do {
                let team = try Self.installedTeam().get()
                guard let asset = release.asset, let sha256 = asset.sha256 else {
                    throw Failure("The release has no notarized Mac download.")
                }
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let zip = try download(asset, sha256: sha256, into: staging)
                try checkCancelled()

                set(.verifying, latest: release.version)
                let unpacked = staging.appendingPathComponent("unpacked", isDirectory: true)
                try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path], log: staging)
                let app = unpacked.appendingPathComponent("iGhostVT.app", isDirectory: true)
                try Self.clearAttributes(app, log: staging)
                try Self.verify(app.path, team: team, version: release.version)
                try checkCancelled()

                try swapIn(app, team: team, version: release.version, log: staging)
            } catch is Cancelled {
                settleCancelled(latest: release.version)
            } catch let failure as Failure {
                set(.failed, latest: release.version, message: failure.message)
            } catch let error as URLError where error.code == .cancelled {
                settleCancelled(latest: release.version)
            } catch {
                set(.failed, latest: release.version, message: error.localizedDescription)
            }
        }

        private func settleCancelled(latest: String?) {
            let hasRelease = lock.withLock { () -> Bool in
                isCancelled = false
                return release != nil
            }
            DaemonFileLog.log("update: cancelled")
            set(hasRelease ? .available : .idle, latest: latest)
        }

        private func download(_ asset: Asset, sha256: String, into folder: URL) throws -> URL {
            let destination = folder.appendingPathComponent(asset.name)
            let done = DispatchSemaphore(value: 0)
            let box = ResultBox<Void>()
            var request = URLRequest(url: asset.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            let task = URLSession.shared.downloadTask(with: request) { location, response, error in
                defer { done.signal() }
                box.result = Result {
                    if let error {
                        throw error
                    }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? (asset.url.isFileURL ? 200 : 0)
                    guard let location, status == 200 else {
                        throw Failure("GitHub answered with an unexpected response (\(status)).")
                    }
                    try FileManager.default.moveItem(at: location, to: destination)
                }
            }
            let observation = task.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
                let step = (progress.fractionCompleted * 100).rounded(.down) / 100
                self?.noteProgress(step)
            }
            let isCancelled = lock.withLock { () -> Bool in
                download = task
                return self.isCancelled
            }
            if isCancelled {
                task.cancel()
            }
            task.resume()
            done.wait()
            observation.invalidate()
            lock.withLock { download = nil }
            try box.result?.get()
            guard try Self.checksum(of: destination) == sha256 else {
                throw Failure("The download did not match the checksum GitHub reports for it, so it was not installed.")
            }
            return destination
        }

        private func noteProgress(_ step: Double) {
            lock.withLock {
                guard snapshot.state == .downloading, step > (snapshot.progress ?? 0) else { return }
                snapshot.progress = step
            }
        }

        private static func checksum(of file: URL) throws -> String {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }

        /// Clears quarantine/xattrs so Gatekeeper does not translocate the next launch.
        private static func clearAttributes(_ bundle: URL, log: URL) throws {
            try run("/usr/bin/xattr", ["-cr", bundle.path], log: log)
        }

        private static func verify(_ path: String, team: String, version: String) throws {
            var status = stat()
            guard lstat(path, &status) == 0, (status.st_mode & S_IFMT) == S_IFDIR else {
                throw Failure("The download holds no iGhostVT.app.")
            }
            guard let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist") as? [String: Any],
                  info["CFBundleIdentifier"] as? String == bundleIdentifier,
                  let expected = ReleaseVersion(version),
                  let found = ReleaseVersion(info: info),
                  found.components == expected.components,
                  expected.build == 0 || found.build == expected.build
            else {
                throw Failure("The download is not iGhostVT \(version).")
            }
            let developerID = developerIDRequirement(team: team)
            try validate(
                path,
                requirement: "\(developerID) and identifier \"\(bundleIdentifier)\" and notarized",
                team: team
            )
            for helper in helperExecutables {
                let helperPath = path + "/Contents/MacOS/" + helper
                guard access(helperPath, X_OK) == 0 else {
                    throw Failure("The download is missing \(helper).")
                }
                try validate(helperPath, requirement: developerID, team: team)
            }
        }

        private static func validate(_ path: String, requirement text: String, team: String) throws {
            var code: SecStaticCode?
            var requirement: SecRequirement?
            guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
                  let code,
                  SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
                  let requirement
            else {
                throw Failure("The download's signature could not be read.")
            }
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
            var error: Unmanaged<CFError>?
            let status = SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error)
            guard status == errSecSuccess else {
                let reason = error?.takeRetainedValue().localizedDescription ?? "OSStatus \(status)"
                DaemonFileLog.log("update: \(path) failed its check: \(reason)")
                let signer = teamIdentifier(of: path)
                if signer != team {
                    throw Failure("The download is signed by \(signer.map { "team \($0)" } ?? "no Developer ID"), not by the team that signed this copy (\(team)), so it was not installed.")
                }
                throw Failure("The download's signature is not valid, so it was not installed.")
            }
        }

        private func swapIn(_ app: URL, team: String, version: String, log: URL) throws {
            let incoming = "/Applications/" + Self.incomingPrefix + String(getpid())
            try? FileManager.default.removeItem(atPath: incoming)
            try Self.run("/usr/bin/ditto", ["--norsrc", "--noextattr", "--noqtn", app.path, incoming], log: log)
            do {
                try Self.clearAttributes(URL(fileURLWithPath: incoming), log: log)
                try Self.verify(incoming, team: team, version: version)
                try checkCancelled()
            } catch {
                try? FileManager.default.removeItem(atPath: incoming)
                throw error
            }
            set(.installing, latest: version)
            // Snapshot running pids before swap (after swap their executable path moves under `incoming`).
            let runningApp = Self.runningAppIDs()
            guard renamex_np(incoming, Self.destination, UInt32(RENAME_SWAP)) == 0 else {
                let reason = String(cString: strerror(errno))
                try? FileManager.default.removeItem(atPath: incoming)
                throw Failure("The new copy could not be put in place: \(reason).")
            }
            set(.installed, latest: version)
            DaemonFileLog.log("update: iGhostVT \(version) is in place; the app \(runningApp.isEmpty ? "is opened" : "is asked to quit")")
            if runningApp.isEmpty {
                removeOldCopy(at: incoming)
                try? Self.run("/usr/bin/open", ["-g", Self.destination], log: log)
                return
            }
            // Watch exits before posting quit so the new copy opens only after the old one leaves (avoids duplicate Dock icons).
            let exits = ExitWatch(runningApp)
            notify_post(iGhostVTProtocol.updateQuitNotification)
            if exits.wait(timeout: Self.quitTimeout) {
                removeOldCopy(at: incoming)
                Self.reopen(log: log)
                return
            }
            // Fallback for older running apps that only observe `updateInstalledNotification`.
            DaemonFileLog.log("update: the app did not quit; asking it to relaunch itself")
            notify_post(iGhostVTProtocol.updateInstalledNotification)
            removeOldCopy(at: incoming)
            if exits.wait(timeout: Self.lateQuitTimeout) {
                usleep(2_000_000)
                if Self.runningAppIDs().isEmpty {
                    Self.reopen(log: log)
                }
            }
        }

        private func removeOldCopy(at incoming: String) {
            do {
                try FileManager.default.removeItem(atPath: incoming)
            } catch {
                DaemonFileLog.log("update: the old copy stays at \(incoming): \(error.localizedDescription)")
            }
        }

        private static func reopen(log: URL) {
            for attempt in 1 ... 3 {
                usleep(attempt == 1 ? 300_000 : 1_000_000)
                try? run("/usr/bin/open", [destination], log: log)
                for _ in 0 ..< 30 {
                    if !runningAppIDs().isEmpty {
                        DaemonFileLog.log("update: opened the new copy")
                        return
                    }
                    usleep(100_000)
                }
            }
            DaemonFileLog.log("update: the new copy did not open; it opens at the next login, or by hand")
        }

        private final class ExitWatch {
            private let queue = kqueue()
            private var left = 0

            init(_ ids: [pid_t]) {
                guard queue >= 0 else { return }
                for id in ids {
                    var change = kevent(
                        ident: UInt(id),
                        filter: Int16(EVFILT_PROC),
                        flags: UInt16(EV_ADD | EV_ONESHOT),
                        fflags: NOTE_EXIT,
                        data: 0,
                        udata: nil,
                    )
                    if kevent(queue, &change, 1, nil, 0, nil) == 0 {
                        left += 1
                    }
                }
            }

            deinit {
                if queue >= 0 {
                    close(queue)
                }
            }

            func wait(timeout: TimeInterval) -> Bool {
                guard queue >= 0 else { return false }
                let deadline = Date().addingTimeInterval(timeout)
                while left > 0 {
                    let remaining = deadline.timeIntervalSinceNow
                    guard remaining > 0 else { return false }
                    var wait = timespec(
                        tv_sec: Int(remaining),
                        tv_nsec: Int((remaining - remaining.rounded(.down)) * 1_000_000_000),
                    )
                    var event = kevent()
                    let count = kevent(queue, nil, 0, &event, 1, &wait)
                    if count > 0 {
                        left -= 1
                    } else if count < 0, errno != EINTR {
                        return false
                    }
                }
                return true
            }
        }

        private static func runningAppIDs() -> [pid_t] {
            let target = destination + "/" + appExecutable
            let count = proc_listallpids(nil, 0)
            guard count > 0 else { return [] }
            var pids = [pid_t](repeating: 0, count: Int(count) + 32)
            let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            var running: [pid_t] = []
            for pid in pids.prefix(Int(max(filled, 0))) where pid > 0 {
                var info = proc_bsdshortinfo()
                guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdshortinfo>.size)) > 0,
                      info.pbsi_uid == getuid(),
                      proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0
                else { continue }
                if String(cString: buffer) == target {
                    running.append(pid)
                }
            }
            return running
        }

        /// Redirects output to a file (pipes could fill and stall) and sets `POSIX_SPAWN_CLOEXEC_DEFAULT` to isolate PTYs/sockets.
        private static func run(_ tool: String, _ arguments: [String], log: URL) throws {
            let output = log.appendingPathComponent("tool.log").path
            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_addopen(&actions, 1, output, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
            posix_spawn_file_actions_adddup2(&actions, 1, 2)
            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
            let argv: [UnsafeMutablePointer<CChar>?] = ([tool] + arguments).map { strdup($0) } + [nil]
            defer { argv.forEach { free($0) } }
            var pid: pid_t = 0
            let spawned = posix_spawn(&pid, tool, &actions, &attributes, argv, environ)
            guard spawned == 0 else {
                throw Failure(
                    "\((tool as NSString).lastPathComponent) could not start: \(String(cString: strerror(spawned)))."
                )
            }
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            guard decodeExitStatus(status) == 0 else {
                let said = (try? String(contentsOfFile: output, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                DaemonFileLog.log("update: \(tool) \(arguments.joined(separator: " ")) failed (\(status)): \(said)")
                throw Failure("\((tool as NSString).lastPathComponent) failed\(said.isEmpty ? "" : ": \(said)")")
            }
        }
    #endif
}

#if os(macOS)
    private final class ResultBox<Value>: @unchecked Sendable {
        var result: Result<Value, Error>?
    }
#endif
