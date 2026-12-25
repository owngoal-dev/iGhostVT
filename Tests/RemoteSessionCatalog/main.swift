import Combine
import Foundation

// A paired device is asked for its terminals as soon as it is found, not at the next poll half a minute later
// (iGhostVT/Backend/Remote/RemoteSessionCatalog.swift). The directory's lists are `@Published`, as the app's are: sent
// ahead of the write.

@MainActor
final class RemoteHostDirectory {
    struct Host {
        let id: String
    }

    static let shared = RemoteHostDirectory()
    @Published var hosts: [Host] = []
    @Published var paired: [Host] = []
    @Published var relayHosts: [String: Int] = [:]

    var reachablePaired: [Host] {
        paired.filter(isReachable)
    }

    func isReachable(_ host: Host) -> Bool {
        hosts.contains { $0.id == host.id } || relayHosts[host.id] != nil
    }

    func mismatchedVersion(of _: String) -> String? {
        nil
    }

    func refreshRelay(force _: Bool = false) async {}
}

@MainActor
final class RecentDirectoryStore {
    static let shared = RecentDirectoryStore()
    @Published var remoteEntries: [String: Int] = [:]
}

enum XPCDaemonTransport {
    enum Endpoint {
        case remote(hostID: String)
    }

    struct SessionSummary: Equatable, Sendable {
        let id: UInt64
    }

    static func listSessions(at endpoint: Endpoint, completion: @escaping @Sendable ([SessionSummary]?) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if case let .remote(hostID) = endpoint {
                    asked.append(hostID)
                }
            }
            completion([])
        }
    }
}

enum AppActivity {
    static let didBecomeActive = Notification.Name("active")
    static let willResignActive = Notification.Name("inactive")
}

enum NetworkPathWatcher {
    static let pathDidChange = Notification.Name("path")
    static let isSatisfiedKey = "satisfied"
}

@MainActor
enum AppWindows {
    static func rebuildMenus() {}
}

var asked: [String] = []
var failures = 0

@MainActor
func check(_ expected: [String], _ what: String, after change: () -> Void) {
    asked = []
    change()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    let passed = asked.sorted() == expected
    failures += passed ? 0 : 1
    print("  \(passed ? "ok  " : "FAIL") \(what): asked \(asked)")
}

MainActor.assumeIsolated {
    let directory = RemoteHostDirectory.shared
    print("session catalog: devices come and go")
    directory.paired = [.init(id: "a"), .init(id: "b")]
    RemoteSessionCatalog.shared.start()
    check([], "none is there at first") {}
    check(["a"], "found on the network") { directory.hosts = [.init(id: "a")] }
    check([], "the same list again") { directory.hosts = [.init(id: "a")] }
    check(["a", "b"], "found at the relay") { directory.relayHosts = ["b": 1] }
    print(failures == 0 ? "session catalog: all checks passed" : "session catalog: \(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}
