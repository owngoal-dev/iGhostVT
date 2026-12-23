@preconcurrency import XPC

/// Daemon protocol link: local XPC or remote TLS (`ighostvtd-remote`).
/// Delivers all replies, events, and `.lost` on the link's queue; a dead link
/// answers pending replies with an empty dictionary (`operationFailed`).
protocol DaemonLink: AnyObject, Sendable {
    func activate(_ handler: @escaping @Sendable (DaemonLinkEvent) -> Void)
    func send(_ message: xpc_object_t)
    func send(_ message: xpc_object_t, reply: @escaping @Sendable (xpc_object_t) -> Void)
    /// Pauses delivery and exerts backpressure on the sender until resumed.
    /// Callable from any thread, including mid-delivery on the link's queue.
    func setReceivingPaused(_ paused: Bool)
    func cancel()
    /// Called from the `.lost` handler, on the link's queue: a connection to
    /// the same device the link dialled before it gave up (see
    /// `DaemonEndpoint.makeLink(queue:dialsReplacement:)`), not activated
    /// yet and now the caller's to activate or cancel; nil if there is none.
    func takeReplacement() -> DaemonLink?
    /// Tab links: `moveOver` is called on the link's queue when a better
    /// connection to the same host is through — direct, where this link is
    /// relayed or on an expensive network — and waits in
    /// `takeReplacement()`; one the owner leaves there is closed unused.
    func offerBetterConnections(_ moveOver: @escaping @Sendable () -> Void)
    /// Read on the link's queue: false once it has failed or been cancelled.
    var isLive: Bool { get }
    /// Read on the link's queue: whether an attach went out on a connection
    /// this link has since let go, unanswered. It may still reach the host,
    /// and take the session from this link.
    var leftAttachBehind: Bool { get }
}

extension DaemonLink {
    func takeReplacement() -> DaemonLink? {
        nil
    }

    func offerBetterConnections(_: @escaping @Sendable () -> Void) {}

    var isLive: Bool {
        true
    }

    var leftAttachBehind: Bool {
        false
    }
}

enum DaemonLinkEvent: @unchecked Sendable {
    case message(xpc_object_t)
    /// Link died unexpectedly (not emitted for `cancel()`).
    case lost
}
