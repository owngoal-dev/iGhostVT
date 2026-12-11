import Darwin
import Dispatch

extension DispatchTime {
    /// Non-underflowing monotonic elapsed nanoseconds since `earlier`.
    func elapsedNanoseconds(since earlier: DispatchTime) -> UInt64 {
        uptimeNanoseconds > earlier.uptimeNanoseconds ? uptimeNanoseconds - earlier.uptimeNanoseconds : 0
    }
}

/// Writes the whole buffer, retrying short writes and EINTR; returns false on any other error.
func writeFully(_ descriptor: Int32, _ buffer: UnsafeRawBufferPointer) -> Bool {
    guard var pointer = buffer.baseAddress else { return true }
    var remaining = buffer.count
    while remaining > 0 {
        let written = Darwin.write(descriptor, pointer, remaining)
        if written > 0 {
            pointer += written
            remaining -= written
            continue
        }
        if written < 0, errno == EINTR {
            continue
        }
        return false
    }
    return true
}

enum NonBlockingWriteOutcome {
    case wrote(Int)
    case wouldBlock
    case failed
}

/// Non-blocking single write retrying EINTR.
func writeAvailable(_ descriptor: Int32, _ buffer: UnsafeRawBufferPointer) -> NonBlockingWriteOutcome {
    guard let base = buffer.baseAddress, !buffer.isEmpty else { return .wrote(0) }
    while true {
        let written = Darwin.write(descriptor, base, buffer.count)
        if written > 0 {
            return .wrote(written)
        }
        if written < 0 {
            if errno == EINTR {
                continue
            }
            if errno == EAGAIN {
                return .wouldBlock
            }
        }
        return .failed
    }
}

/// Lazily created `DispatchSourceWrite` keeping `suspend`/`resume` balanced so cancel never traps on a suspended source.
struct ManagedWriteSource {
    private var source: DispatchSourceWrite?
    private var isArmed = false

    mutating func arm(descriptor: Int32, queue: DispatchQueue, handler: @escaping () -> Void) {
        guard !isArmed else { return }
        if let source {
            source.resume()
        } else {
            let created = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)
            created.setEventHandler(handler: handler)
            // Created suspended; `activate` counts as the first resume.
            source = created
            created.activate()
        }
        isArmed = true
    }

    mutating func disarm() {
        guard isArmed else { return }
        source?.suspend()
        isArmed = false
    }

    mutating func cancel() {
        guard let source else { return }
        if !isArmed {
            source.resume()
        }
        source.cancel()
        self.source = nil
        isArmed = false
    }
}

/// Drops the consumed prefix once it outweighs remaining bytes, keeping storage within 2× live bytes.
@discardableResult
func compactConsumedPrefix(_ buffer: inout [UInt8], offset: inout Int) -> Int {
    guard offset > buffer.count - offset else { return 0 }
    let removed = offset
    buffer.removeFirst(removed)
    offset = 0
    return removed
}

/// `waitpid(WNOHANG)` retried through EINTR: pid once reaped, 0 if not yet waitable, -1 on error.
func waitNoHang(_ pid: pid_t, status: inout Int32) -> pid_t {
    while true {
        let result = waitpid(pid, &status, WNOHANG)
        if result < 0, errno == EINTR {
            continue
        }
        return result
    }
}

/// Decodes a `waitpid` status into shell exit convention (0–255, or 128+signal), or -1 if `waitResult < 0`.
func decodeExitStatus(_ status: Int32, waitResult: pid_t = 1) -> Int32 {
    if waitResult < 0 {
        return -1
    }
    return status & 0x7F == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F)
}
