import Dispatch
import Foundation
@preconcurrency import XPC

#if !GHOST_REMOTE
    @_silgen_name("xpc_connection_create_mach_service")
    private func ighostvtCreateMachServiceConnection(
        _ name: UnsafePointer<CChar>,
        _ queue: DispatchQueue?,
        _ flags: UInt64,
    ) -> xpc_connection_t?
#endif

// MARK: - Local

final class XPCDaemonLink: DaemonLink, @unchecked Sendable {
    private let connection: xpc_connection_t
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var isCancelled = false
    private var isActivated = false
    /// Must be resumed before cancel: libxpc aborts if a suspended connection is released.
    private var isSuspended = false

    init?(queue: DispatchQueue) {
        // Ghost Remote has no local daemon.
        #if GHOST_REMOTE
            return nil
        #else
            guard let connection = iGhostVTProtocol.serviceName.withCString({
                ighostvtCreateMachServiceConnection($0, queue, 0)
            }) else { return nil }
            self.connection = connection
            self.queue = queue
        #endif
    }

    func activate(_ handler: @escaping @Sendable (DaemonLinkEvent) -> Void) {
        xpc_connection_set_event_handler(connection) { [weak self] event in
            autoreleasepool {
                if xpc_get_type(event) == iGhostVTXPC.typeError {
                    guard let self, !self.lock.withLock({ self.isCancelled }) else { return }
                    handler(.lost)
                } else {
                    handler(.message(event))
                }
            }
        }
        xpc_connection_activate(connection)
        lock.withLock { isActivated = true }
    }

    func send(_ message: xpc_object_t) {
        xpc_connection_send_message(connection, message)
    }

    func send(_ message: xpc_object_t, reply: @escaping @Sendable (xpc_object_t) -> Void) {
        xpc_connection_send_message_with_reply(connection, message, queue, reply)
    }

    func setReceivingPaused(_ paused: Bool) {
        lock.withLock {
            guard isActivated, !isCancelled, paused != isSuspended else { return }
            isSuspended = paused
            if paused {
                xpc_connection_suspend(connection)
            } else {
                xpc_connection_resume(connection)
            }
        }
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            if isSuspended {
                isSuspended = false
                xpc_connection_resume(connection)
            }
        }
        xpc_connection_cancel(connection)
    }
}
