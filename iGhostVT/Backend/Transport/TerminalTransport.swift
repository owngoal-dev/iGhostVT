import Foundation

/// Byte-stream transport for libghostty's host-managed terminal surface.
protocol TerminalTransport: AnyObject {
    /// Delivered on a transport queue. Emit `.connected` outside any lock
    /// `updateViewport` takes, since the host re-enters `updateViewport` inline.
    var onEvent: (@Sendable (TerminalTransportEvent) -> Void)? { get set }

    var endpointDescription: String { get }

    /// When `takingOver` is true, takes the session from another peer instead of reporting `.heldElsewhere`.
    func connect(takingOver: Bool)

    func send(_ data: Data)

    /// `completion` runs once the host has all that was sent before, or nothing reaches it any more. On any thread.
    func flush(_ completion: @escaping @Sendable () -> Void)

    /// Called before `connect`, on grid changes, and inline from `.connected` under the host's ordering lock.
    /// Must not block or call back synchronously; repeat sizes are ignored.
    func updateViewport(columns: Int, rows: Int)

    /// Fire-and-forget update of session metadata stored on the daemon.
    func setSessionAttributes(_ attributes: [String: String])

    /// Pauses or resumes output delivery (exerting backpressure). Callable from any thread.
    func setReceivingPaused(_ paused: Bool)

    func disconnect()

    /// After `.interrupted`: the lost link already dialled a replacement
    /// connection, and `connect` on this same transport reattaches over it
    /// at once. Callable from any thread.
    var canReconnectInPlace: Bool { get }
}

enum TerminalTransportEvent: Sendable {
    case state(TerminalTransportState)
    /// `replay` marks historical scrollback; ZMODEM must not scan it for live triggers.
    case received(Data, replay: Bool)
    case processName(String, isShell: Bool)
    case currentDirectory(TerminalDirectory)
    case sessionAttributes([String: String], isResumed: Bool)
    /// Sent once per paste when the daemon drops trailing chunks due to input backlog.
    case inputRefused
    /// Sent right after `.state(.connected)`: true if reattached, false if freshly opened.
    case sessionResumed(Bool)
    /// Sent before replay when attaching mid-ZMODEM transfer.
    case transferUnderway
    /// Sent after an attach's replay or missed bytes.
    case attachSettled
}

enum TerminalTransportState: Sendable, Equatable {
    case connecting
    case connected
    /// Link dropped while the session may still be alive and reattachable.
    case interrupted(reason: String?)
    /// Final: session ended or connection refused.
    case disconnected(reason: String?)
    /// Session is active on another peer (`holder` names the device if remote).
    case heldElsewhere(holder: String?)
}
