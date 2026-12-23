//
//  HostUpdate.swift
//  iGhostVT
//

import UIKit
import XPC

/// Status of a Mac's self-update (`iGhostVTOperation.hostUpdate`).
struct HostUpdateStatus: Sendable {
    var state: HostUpdateState
    var installedVersion: String
    var latestVersion: String?
    var progress: Double?
    var message: String?
    /// Hello was refused due to a release-line mismatch; `installedVersion` holds that line.
    var isOtherLine = false
    var keepsSessions = false
}

/// One-shot `hostUpdate` client and status polling helper.
enum HostUpdateClient {
    static func ask(
        at endpoint: DaemonEndpoint,
        check: Bool = false,
        install: Bool = false,
        cancel: Bool = false,
        timeout: TimeInterval = 15,
    ) async -> HostUpdateStatus? {
        await endpoint.request(
            .hostUpdate,
            queueLabel: "wiki.qaq.ighostvt.client.update",
            timeout: timeout,
            configure: { request in
                if check {
                    xpc_dictionary_set_bool(request, iGhostVTWireKey.updateCheck, true)
                }
                if install {
                    xpc_dictionary_set_bool(request, iGhostVTWireKey.updateInstall, true)
                }
                if cancel {
                    xpc_dictionary_set_bool(request, iGhostVTWireKey.updateCancel, true)
                }
            },
            onHelloFailure: { reply in
                guard XPCWire.replyCode(of: reply) == .unsupportedVersion, endpoint.isRemote else { return nil }
                let theirs = XPCWire.string(iGhostVTWireKey.appVersion, in: reply) ?? ""
                return HostUpdateStatus(
                    state: .unsupported,
                    installedVersion: theirs,
                    message: RemoteVersionText.mismatch(theirs: theirs, name: endpoint.remoteHostName),
                    isOtherLine: true,
                )
            },
            decode: status(in:),
        )
    }

    /// Polls `endpoint` until `isSettled` returns true, `shouldContinue` turns false, or two consecutive asks fail.
    @MainActor
    static func follow(
        _ first: HostUpdateStatus?,
        at endpoint: DaemonEndpoint,
        interval: () -> UInt64 = { 700_000_000 },
        shouldContinue: () -> Bool,
        isSettled: (HostUpdateStatus) -> Bool = { !$0.state.isBusy },
        onUpdate: (HostUpdateStatus) -> Void,
    ) async -> HostUpdateStatus? {
        var status = first
        var misses = 0
        while shouldContinue() {
            if let status, isSettled(status) {
                return status
            }
            if let status {
                misses = 0
                onUpdate(status)
            } else {
                misses += 1
                if misses >= 2 {
                    return nil
                }
            }
            try? await Task.sleep(nanoseconds: interval())
            guard shouldContinue() else { break }
            status = await ask(at: endpoint)
        }
        return nil
    }

    private static func status(in reply: xpc_object_t) -> HostUpdateStatus? {
        guard XPCWire.replyCode(of: reply) == .success,
              let state = XPCWire.string(iGhostVTWireKey.updateState, in: reply).flatMap(HostUpdateState.init(rawValue:))
        else { return nil }
        return HostUpdateStatus(
            state: state,
            installedVersion: XPCWire.string(iGhostVTWireKey.appVersion, in: reply) ?? "",
            latestVersion: XPCWire.string(iGhostVTWireKey.updateVersion, in: reply),
            progress: xpc_dictionary_get_value(reply, iGhostVTWireKey.updateProgress)
                .map { Double(min(xpc_uint64_get_value($0), 1000)) / 1000 },
            message: XPCWire.string(iGhostVTWireKey.errorMessage, in: reply),
            keepsSessions: xpc_dictionary_get_bool(reply, iGhostVTWireKey.updateKeepsSessions),
        )
    }
}

/// Interactive alert flow for checking and installing a Mac self-update (`MacUpdater`).
@MainActor
final class HostUpdateFlow {
    private static var running: Set<String> = []

    private let endpoint: DaemonEndpoint
    private let hostName: String?
    private weak var window: UIWindow?
    private let unsupported: ((String?) -> Void)?
    private let finished: () -> Void
    private var alert: AlertViewController?
    private var content: AlertViewController.Content?
    private var isCancelled = false
    private var keepsSessions = false

    static func run(
        endpoint: DaemonEndpoint,
        in window: UIWindow?,
        unsupported: ((String?) -> Void)? = nil,
        finished: @escaping () -> Void = {},
    ) {
        let key = Self.key(endpoint)
        guard !running.contains(key) else { return }
        running.insert(key)
        let flow = HostUpdateFlow(
            endpoint: endpoint,
            hostName: endpoint.remoteHostName,
            window: window,
            unsupported: unsupported
        ) {
            running.remove(key)
            finished()
        }
        Task { await flow.start() }
    }

    static func isRunning(_ endpoint: DaemonEndpoint) -> Bool {
        running.contains(key(endpoint))
    }

    private static func key(_ endpoint: DaemonEndpoint) -> String {
        switch endpoint {
        case .local: "local"
        case let .remote(hostID): hostID
        }
    }

    private init(
        endpoint: DaemonEndpoint,
        hostName: String?,
        window: UIWindow?,
        unsupported: ((String?) -> Void)?,
        finished: @escaping () -> Void,
    ) {
        self.endpoint = endpoint
        self.hostName = hostName
        self.window = window
        self.unsupported = unsupported
        self.finished = finished
    }

    private var isRemote: Bool {
        endpoint.isRemote
    }

    private var displayName: String {
        hostName ?? String(localized: "the other device")
    }

    // MARK: - Steps

    private func start() async {
        showProgress(String(localized: "Checking for Updates…"), progress: .indeterminate)
        let status = await follow(HostUpdateClient.ask(at: endpoint, check: true))
        guard !isCancelled else { return end() }
        guard let status else {
            return conclude(
                title: String(localized: "Unable to Check for Updates"),
                message: isRemote
                    ? String(localized: "\(displayName) did not answer. Check that it is on and try again.")
                    : String(localized: "The terminal helper did not answer."),
                orUnsupported: true,
            )
        }
        keepsSessions = status.keepsSessions
        switch status.state {
        case .unsupported:
            conclude(
                title: String(localized: "Updates Not Available"),
                message: status.message ?? "",
                orUnsupported: true
            )
        case .upToDate:
            conclude(
                title: String(localized: "No Update Available"),
                message: isRemote
                    ? String(localized: "\(displayName) runs iGhostVT \(status.installedVersion), the latest version.")
                    : String(localized: "iGhostVT \(status.installedVersion) is the latest version."),
            )
        case .available:
            closeProgress { self.confirm(status) }
        case .installed:
            closeProgress { self.showInstalled(version: status.latestVersion ?? "") }
        default:
            conclude(
                title: String(localized: "Unable to Check for Updates"),
                message: status.message ?? String(localized: "Unable to complete this action. Try again."),
            )
        }
    }

    private func confirm(_ status: HostUpdateStatus) {
        let version = status.latestVersion ?? ""
        let message = switch (isRemote, status.keepsSessions) {
        case (true, true):
            String(localized: "\(displayName) runs iGhostVT \(status.installedVersion). It downloads the notarized update, installs it only if it is signed by the same team, and relaunches iGhostVT.")
        case (true, false):
            String(localized: "\(displayName) runs iGhostVT \(status.installedVersion). It downloads the notarized update, installs it only if it is signed by the same team, and relaunches iGhostVT. Every terminal on \(displayName) ends.")
        case (false, true):
            String(localized: "iGhostVT downloads the notarized update, installs it only if it is signed by the same team, and relaunches.")
        case (false, false):
            String(localized: "iGhostVT downloads the notarized update, installs it only if it is signed by the same team, and relaunches. Every terminal on this Mac ends.")
        }
        present(AlertViewController(
            content: AlertViewController.Content(
                title: isRemote
                    ? String(localized: "Install iGhostVT \(version) on \(displayName)?")
                    : String(localized: "Install iGhostVT \(version)?"),
                message: message,
            ),
            actions: [
                AlertAction("Later") { self.end() },
                AlertAction("Install", kind: .highlighted) {
                    Task { await self.install(version) }
                },
            ],
        ))
    }

    private func install(_ version: String) async {
        showProgress(String(localized: "Downloading iGhostVT \(version)"), progress: .fraction(0))
        var status = await follow(HostUpdateClient.ask(at: endpoint, install: true))
        guard !isCancelled else { return end() }
        // Past the swap the helper restarts, so the answer can be a lost
        // link or a fresh helper that knows of no update (`idle`) — a fast
        // download gets there between two asks. What the host runs now
        // decides.
        if (status?.state ?? .idle) == .idle {
            showProgress(
                String(localized: "Installing iGhostVT \(version)"),
                progress: .indeterminate,
                cancellable: false
            )
            if let settled = await settledVersion(version) {
                status = settled
            }
        }
        guard !isCancelled else { return end() }
        if status?.state == .installed || status?.installedVersion == version {
            return closeProgress { self.showInstalled(version: version) }
        }
        guard let status else {
            // The host stopped answering after the swap: its helper is
            // restarting, which is the end of a good install too.
            return conclude(
                title: String(localized: "Update Sent"),
                message: keepsSessions
                    ? String(localized: "\(displayName) stopped answering while it installed iGhostVT \(version). It is most likely restarting iGhostVT.")
                    : String(localized: "\(displayName) stopped answering while it installed iGhostVT \(version). It is most likely restarting iGhostVT; open new terminals once it is back."),
            )
        }
        conclude(
            title: String(localized: "Unable to Install the Update"),
            message: status.message ?? String(localized: "Unable to complete this action. Try again."),
        )
    }

    private func showInstalled(version: String) {
        guard isRemote else {
            // The app relaunches the moment the Mac says the copy is in
            // place (`MacLaunchAgent.watchForInstalledUpdate`); this is
            // what shows until it does.
            showProgress(String(localized: "Restarting iGhostVT…"), progress: .indeterminate, cancellable: false)
            // Should the relaunch not come, the alert says what to do.
            Task {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                conclude(
                    title: String(localized: "iGhostVT \(version) Installed"),
                    message: String(localized: "Quit iGhostVT and open it again to use the new version."),
                )
            }
            return
        }
        present(AlertViewController(
            title: "iGhostVT \(version) Installed",
            message: keepsSessions
                ? "\(displayName) is restarting iGhostVT."
                : "\(displayName) is restarting iGhostVT. Its terminals ended; open new ones once it is back.",
            actions: [AlertAction("Done", kind: .highlighted) { self.end() }],
        ))
    }

    private func follow(_ first: HostUpdateStatus?) async -> HostUpdateStatus? {
        await HostUpdateClient.follow(
            first,
            at: endpoint,
            shouldContinue: { !self.isCancelled },
            onUpdate: { self.show($0) },
        )
    }

    private func settledVersion(_ version: String) async -> HostUpdateStatus? {
        var last: HostUpdateStatus?
        for _ in 0 ..< 15 where !isCancelled {
            if let status = await HostUpdateClient.ask(at: endpoint, timeout: 5) {
                last = status
                if status.installedVersion == version {
                    return status
                }
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        return last
    }

    private func show(_ status: HostUpdateStatus) {
        guard let content else { return }
        let version = status.latestVersion ?? ""
        switch status.state {
        case .downloading:
            let fraction = status.progress ?? 0
            content.title = String(localized: "Downloading iGhostVT \(version)")
            content.message = fraction.formatted(.percent.precision(.fractionLength(0)))
            content.progress = .fraction(fraction)
        case .verifying:
            content.title = String(localized: "Checking the Signature")
            content.message = String(localized: "iGhostVT \(version)")
            content.progress = .indeterminate
        case .installing:
            content.title = String(localized: "Installing iGhostVT \(version)")
            content.message = ""
            content.progress = .indeterminate
        default:
            break
        }
    }

    // MARK: - Alerts

    private func showProgress(_ title: String, progress: AlertProgress, cancellable: Bool = true) {
        if let content {
            content.title = title
            content.message = ""
            content.progress = progress
            return
        }
        let content = AlertViewController.Content(title: title, progress: progress)
        let alert = AlertViewController(
            content: content,
            // Cancel stops the Mac too: a check, or an install that has not
            // reached the swap. Past it there is nothing left to stop.
            actions: cancellable ? [AlertAction("Cancel") { self.cancel() }] : [],
        )
        alert.onDismissUnanswered = { [weak self] in self?.cancel() }
        self.content = content
        self.alert = alert
        present(alert)
    }

    private func closeProgress(then next: @escaping () -> Void) {
        let alert = alert
        self.alert = nil
        content = nil
        if let alert {
            alert.close(then: next)
        } else {
            next()
        }
    }

    private func conclude(title: String, message: String, orUnsupported: Bool = false) {
        closeProgress {
            if orUnsupported, let unsupported = self.unsupported {
                self.end()
                unsupported(message.isEmpty ? nil : message)
                return
            }
            self.present(AlertViewController(
                content: AlertViewController.Content(title: title, message: message),
                actions: [AlertAction("Done", kind: .highlighted) { self.end() }],
            ))
        }
    }

    private func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        let endpoint = endpoint
        Task.detached { _ = await HostUpdateClient.ask(at: endpoint, cancel: true) }
        end()
    }

    /// Every alert of the flow ends it when something other than a button
    /// takes it down — another alert, its window closing — and one that
    /// cannot be shown at all ends it at once, so the flow never stays
    /// marked as running.
    private func present(_ alert: AlertViewController) {
        // A flow already over (cancelled, or a window that went away)
        // shows nothing more.
        guard !hasEnded else { return }
        if alert.onDismissUnanswered == nil {
            alert.onDismissUnanswered = { [weak self] in self?.end() }
        }
        guard let window = window ?? Self.keyWindow else {
            AppLog.warning(.app, "update: no window to show the update in")
            return end()
        }
        alert.present(in: window)
    }

    private var hasEnded = false

    private func end() {
        guard !hasEnded else { return }
        hasEnded = true
        if let alert {
            self.alert = nil
            content = nil
            alert.close()
        }
        finished()
    }

    static var keyWindow: UIWindow? {
        UIApplication.shared.connectedWindows.first(where: \.isKeyWindow)
    }
}
