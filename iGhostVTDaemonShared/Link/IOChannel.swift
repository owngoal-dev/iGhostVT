import Darwin
import Dispatch
import XPC

/// One end of the framed socket between `ighostvtd` and its child helpers, running on `queue`.
final class IOChannel {
    typealias FrameHandler = (IOWire.Header, UnsafeRawBufferPointer) -> Void

    var onFrame: FrameHandler?
    var onClosed: (() -> Void)?
    var onPendingChange: ((Int) -> Void)?

    private var pendingByteCount = 0

    private let queue: DispatchQueue
    private(set) var descriptor: Int32
    private var readSource: DispatchSourceRead?
    private var writeSource = ManagedWriteSource()
    private(set) var isReadSuspended = false
    private var isClosed = false
    private var isDispatching = false
    private var closesAfterDispatch = false

    private var inbound: [UInt8] = []
    /// What was read past the frame being handled: lost to a program that replaces this one from `onFrame`.
    private(set) var byteCountReadPastFrame = 0
    private var outbound: [UInt8] = []
    private var outboundOffset = 0
    /// Frame boundary at or past `outboundOffset`; advanced lazily for `discardQueuedFrames`.
    private var unstartedBoundary = 0

    private static let retainedCapacity = 256 * 1024

    init(descriptor: Int32, queue: DispatchQueue) {
        self.descriptor = descriptor
        self.queue = queue
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL, 0) | O_NONBLOCK)
    }

    func activate() {
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in
            self?.readAvailable()
        }
        // Close descriptor only after the kqueue registration cancels (writeSource cancels first in `close`).
        let descriptor = descriptor
        source.setCancelHandler {
            Darwin.close(descriptor)
        }
        readSource = source
        source.activate()
    }

    // MARK: - Sending

    @discardableResult
    func send(_ kind: IOWire.Kind, peer: UInt64, tag: UInt64, object: xpc_object_t?) -> Bool {
        guard !isClosed, !closesAfterDispatch else { return false }
        var payload: [UInt8] = []
        if let object {
            guard IOCodec.encode(object, into: &payload) else { return false }
        }
        guard payload.count <= IOWire.maximumPayloadByteCount else { return false }
        let header = IOWire.Header(kind: kind, peer: peer, tag: tag, payloadByteCount: payload.count)
        outbound.reserveCapacity(outbound.count + IOWire.headerByteCount + payload.count)
        IOWire.appendHeader(header, to: &outbound)
        outbound.append(contentsOf: payload)
        flushOutbound()
        return true
    }

    /// Blocking drain so final replies are not lost. False when part of the queue is still unwritten; it stays queued.
    @discardableResult
    func flushBlocking(withinSeconds seconds: Int = 5) -> Bool {
        guard !isClosed, !closesAfterDispatch else { return false }
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(seconds) * 1_000_000_000
        while outboundOffset < outbound.count {
            let outcome = outbound.withUnsafeBytes { bytes in
                writeAvailable(descriptor, UnsafeRawBufferPointer(rebasing: bytes[outboundOffset...]))
            }
            switch outcome {
            case let .wrote(count):
                outboundOffset += count
            case .wouldBlock:
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline else {
                    updatePending()
                    return false
                }
                var writable = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                _ = poll(&writable, 1, Int32(min((deadline - now) / 1_000_000 + 1, 1000)))
            case .failed:
                updatePending()
                return false
            }
        }
        outbound.removeAll()
        outboundOffset = 0
        unstartedBoundary = 0
        writeSource.disarm()
        updatePending()
        return true
    }

    /// Drops unstarted queued frames for a departed `peer`; keeps any partially written frame to preserve framing.
    @discardableResult
    func discardQueuedFrames(forPeer peer: UInt64) -> Int {
        guard !isClosed, outboundOffset < outbound.count else { return 0 }
        advanceUnstartedBoundary()
        guard unstartedBoundary < outbound.count else { return 0 }
        var kept: [UInt8] = []
        var freed = 0
        outbound.withUnsafeBytes { bytes in
            var cursor = unstartedBoundary
            while cursor < bytes.count {
                let rest = UnsafeRawBufferPointer(rebasing: bytes[cursor...])
                guard let header = IOWire.decodeHeader(rest) else {
                    kept.append(contentsOf: rest)
                    return
                }
                let frameCount = IOWire.headerByteCount + header.payloadByteCount
                if header.peer == peer {
                    freed += frameCount
                } else {
                    kept.append(contentsOf: rest[..<frameCount])
                }
                cursor += frameCount
            }
        }
        guard freed > 0 else { return 0 }
        outbound.replaceSubrange(unstartedBoundary..., with: kept)
        if outboundOffset == outbound.count {
            outbound.removeAll(keepingCapacity: outbound.capacity <= Self.retainedCapacity)
            outboundOffset = 0
            unstartedBoundary = 0
            writeSource.disarm()
        }
        updatePending()
        return freed
    }

    private func advanceUnstartedBoundary() {
        outbound.withUnsafeBytes { bytes in
            while unstartedBoundary < outboundOffset {
                let rest = UnsafeRawBufferPointer(rebasing: bytes[unstartedBoundary...])
                guard let header = IOWire.decodeHeader(rest) else { return }
                unstartedBoundary += IOWire.headerByteCount + header.payloadByteCount
            }
        }
    }

    private func flushOutbound() {
        while outboundOffset < outbound.count {
            let outcome = outbound.withUnsafeBytes { bytes in
                writeAvailable(descriptor, UnsafeRawBufferPointer(rebasing: bytes[outboundOffset...]))
            }
            switch outcome {
            case let .wrote(count):
                outboundOffset += count
            case .wouldBlock:
                if outboundOffset > outbound.count - outboundOffset {
                    advanceUnstartedBoundary()
                    unstartedBoundary -= compactConsumedPrefix(&outbound, offset: &outboundOffset)
                }
                writeSource.arm(descriptor: descriptor, queue: queue) { [weak self] in
                    self?.flushOutbound()
                }
                updatePending()
                return
            case .failed:
                close()
                return
            }
        }
        outbound.removeAll(keepingCapacity: outbound.capacity <= Self.retainedCapacity)
        outboundOffset = 0
        unstartedBoundary = 0
        writeSource.disarm()
        updatePending()
    }

    /// Total outbound buffer size (written prefix + pending), used by harness memory bounds.
    var outboundStorageByteCount: Int {
        outbound.count
    }

    private func updatePending() {
        let pending = outbound.count - outboundOffset
        guard pending != pendingByteCount else { return }
        pendingByteCount = pending
        onPendingChange?(pending)
    }

    // MARK: - Receiving

    func suspendReading() {
        guard !isReadSuspended, let readSource else { return }
        isReadSuspended = true
        readSource.suspend()
    }

    func resumeReading() {
        guard isReadSuspended, let readSource else { return }
        isReadSuspended = false
        readSource.resume()
        // Drain frames already buffered before the pause; the socket won't re-fire for them.
        queue.async { [weak self] in
            guard let self, !isClosed, !isReadSuspended else { return }
            if !dispatchCompleteFrames() {
                close()
            }
        }
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { destination -> Int in
                Darwin.read(descriptor, destination.baseAddress!, destination.count)
            }
            if count > 0 {
                inbound.append(contentsOf: chunk[0 ..< count])
                guard dispatchCompleteFrames() else {
                    close()
                    return
                }
                // One read per event prevents output floods from starving the control queue.
                return
            }
            if count < 0, errno == EINTR {
                continue
            }
            if count < 0, errno == EAGAIN {
                return
            }
            close()
            return
        }
    }

    private func dispatchCompleteFrames() -> Bool {
        var consumed = 0
        var malformed = false
        isDispatching = true
        inbound.withUnsafeBytes { bytes in
            while bytes.count - consumed >= IOWire.headerByteCount {
                let rest = UnsafeRawBufferPointer(rebasing: bytes[consumed...])
                guard let header = IOWire.decodeHeader(rest) else {
                    malformed = true
                    return
                }
                let frameCount = IOWire.headerByteCount + header.payloadByteCount
                guard rest.count >= frameCount else { return }
                let payload = UnsafeRawBufferPointer(
                    rebasing: rest[IOWire.headerByteCount ..< frameCount],
                )
                byteCountReadPastFrame = rest.count - frameCount
                onFrame?(header, payload)
                consumed += frameCount
                if closesAfterDispatch || isReadSuspended {
                    return
                }
            }
        }
        isDispatching = false
        byteCountReadPastFrame = 0
        if closesAfterDispatch {
            close()
            return true
        }
        if malformed {
            return false
        }
        if consumed > 0 {
            if consumed == inbound.count {
                inbound.removeAll(keepingCapacity: inbound.capacity <= Self.retainedCapacity)
            } else {
                inbound.removeFirst(consumed)
            }
        }
        return true
    }

    /// Asked for while a frame is being handled, it happens once that frame's handler returns.
    func close() {
        guard !isClosed else { return }
        guard !isDispatching else {
            closesAfterDispatch = true
            return
        }
        isClosed = true
        writeSource.cancel()
        if let readSource {
            if isReadSuspended {
                readSource.resume()
                isReadSuspended = false
            }
            readSource.cancel()
            self.readSource = nil
        } else {
            Darwin.close(descriptor)
        }
        descriptor = -1
        outbound.removeAll()
        outboundOffset = 0
        unstartedBoundary = 0
        inbound.removeAll()
        pendingByteCount = 0
        onClosed?()
    }
}
