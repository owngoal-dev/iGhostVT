import Darwin
import Dispatch
import XPC

/// The Mach service's listening end; a check-in launchd refuses arrives as an error after `activate` and is asked again.
final class ServiceListener {
    /// Mutable for test harnesses.
    static var retryDelays: [DispatchTimeInterval] = [
        .milliseconds(200), .milliseconds(500), .seconds(1), .seconds(2), .seconds(3),
    ]

    private let name: String
    private let queue: DispatchQueue
    private let onConnection: (xpc_connection_t) -> Void
    private let onLost: () -> Void
    private var connection: xpc_connection_t?
    private var generation = 0
    private(set) var refusals = 0
    private var isSuspended = false

    init(
        name: String,
        queue: DispatchQueue,
        onConnection: @escaping (xpc_connection_t) -> Void,
        onLost: @escaping () -> Void,
    ) {
        self.name = name
        self.queue = queue
        self.onConnection = onConnection
        self.onLost = onLost
    }

    func start() -> Bool {
        guard connection == nil else { return true }
        guard let created = name.withCString({
            ighostvtCreateMachServiceListener($0, queue, PrivateSystemConstant.machServiceListener)
        }) else { return false }
        generation += 1
        let generation = generation
        connection = created
        xpc_connection_set_event_handler(created) { [weak self] event in
            autoreleasepool {
                self?.handle(event, generation: generation)
            }
        }
        let startsSuspended = isSuspended
        xpc_connection_activate(created)
        if startsSuspended {
            xpc_connection_suspend(created)
        }
        return true
    }

    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        if let connection {
            xpc_connection_suspend(connection)
        }
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        if let connection {
            xpc_connection_resume(connection)
        }
    }

    private func handle(_ event: xpc_object_t, generation: Int) {
        let type = xpc_get_type(event)
        if type == iGhostVTXPC.typeConnection {
            guard generation == self.generation else { return xpc_connection_cancel(event) }
            refusals = 0
            return onConnection(event)
        }
        guard type == iGhostVTXPC.typeError, generation == self.generation else { return }
        let reason = iGhostVTXPC.description(ofError: event)
        guard event === iGhostVTXPC.errorConnectionInvalid else {
            DaemonFileLog.log("listener: \(reason)")
            return
        }
        // libxpc traps if a suspended connection is released without a balancing resume.
        if isSuspended, let connection {
            xpc_connection_resume(connection)
        }
        connection = nil
        refused(reason)
    }

    private func refused(_ reason: String) {
        refusals += 1
        guard refusals <= Self.retryDelays.count else {
            DaemonFileLog.log("listener: \(name) was not handed to this process in \(refusals) attempt(s) (\(reason))")
            return onLost()
        }
        DaemonFileLog.log(
            "listener: \(name) was not handed to this process (\(reason)), attempt \(refusals); asking again"
        )
        queue.asyncAfter(deadline: .now() + Self.retryDelays[refusals - 1]) { [weak self] in
            guard let self, connection == nil else { return }
            if !start() {
                refused("no listener could be made")
            }
        }
    }
}
