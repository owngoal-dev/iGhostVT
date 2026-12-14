import Compression
import Foundation
import Network
import XPC

/// `IOWire` framing over an `NWConnection` on `queue`. Tracks unqueued network bytes
/// (`pendingByteCount`) and plain-equivalent stream bytes for flow-control windowing.
final class RemoteFrameConnection: @unchecked Sendable {
    let connection: NWConnection
    let queue: DispatchQueue

    /// A decoded frame. `nil` objects never reach it.
    var onFrame: ((IOWire.Header, xpc_object_t) -> Void)?
    /// The connection is ready (TLS done), once.
    var onReady: (() -> Void)?
    /// The connection is over, once, whatever ended it.
    var onClosed: ((String) -> Void)?
    /// `pendingByteCount` changed.
    var onPendingChange: ((Int) -> Void)?

    /// The largest payload a received frame may carry; a header announcing
    /// more ends the connection before any of it is buffered or decoded.
    /// Raise it once the other end is trusted with more.
    var maximumPayloadByteCount = IOWire.maximumPayloadByteCount
    /// Sends large payloads compressed (`RemoteFrameCompression`): the
    /// host's side of a link whose hello offered it.
    var compressesOutput = false
    /// Takes compressed frames: the device's side, which offered it. A
    /// compressed frame on a link that never offered ends the connection.
    var acceptsCompressedInput = false
    /// Frames left to send plain after one that did not shrink: a stream
    /// that does not compress (`sz` of a zip) is not tried frame by frame.
    private var plainFramesAfterMiss = 0
    private(set) var pendingByteCount = 0
    /// Plain-equivalent frame bytes sent/received so compressed frames do not inflate the link window.
    private(set) var sentByteCount: UInt64 = 0
    private(set) var receivedByteCount: UInt64 = 0
    /// What actually arrived, compressed or not, for measuring.
    private(set) var receivedWireByteCount: UInt64 = 0
    /// LZFSE's decoder scratch, made with the first compressed frame and
    /// used only on `queue`.
    private var decodeScratch: UnsafeMutableRawPointer?
    private var acknowledgedByteCount: UInt64 = 0
    /// When the last receipt left, in uptime nanoseconds.
    private var acknowledgedAt: UInt64 = 0
    private var buffer: [UInt8] = []
    private var isClosed = false
    private var isReady = false
    /// No frame is handed out and nothing more read off the network: the
    /// owner cannot take more yet (`setReceivingPaused`). What is in
    /// `buffer` waits there, and TCP holds the rest back at the sender.
    private var isReceivePaused = false
    /// A `receive` is outstanding on the connection.
    private var isReceiving = false
    /// `closeWhenFlushed` is waiting for the last sends to leave.
    private var isDraining = false
    /// Held while draining: the owner has usually let go by then, and the
    /// send completions only hold this weakly.
    private var retainedWhileDraining: RemoteFrameConnection?

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    deinit {
        decodeScratch?.deallocate()
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            self?.handle(state)
        }
        connection.start(queue: queue)
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard !isReady else { return }
            isReady = true
            onReady?()
            receive()
        case let .waiting(error):
            close(reason: "waiting: \(error)")
        case let .failed(error):
            close(reason: "failed: \(error)")
        case .cancelled:
            close(reason: "cancelled")
        default:
            break
        }
    }

    private func receive() {
        guard !isReceiving, !isReceivePaused, !isClosed else { return }
        isReceiving = true
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !isClosed else { return }
            isReceiving = false
            if let data, !data.isEmpty {
                receivedWireByteCount += UInt64(data.count)
                buffer.append(contentsOf: data)
                guard drainFrames() else { return }
            }
            if let error {
                close(reason: "receive: \(error)")
            } else if isComplete {
                close(reason: "closed by the other end")
            } else {
                receive()
            }
        }
    }

    /// Stops handing out frames — at once, between two of them, when called
    /// from an `onFrame` — and reading the network; resuming hands out what
    /// waited and reads on. On `queue`.
    func setReceivingPaused(_ paused: Bool) {
        guard paused != isReceivePaused else { return }
        isReceivePaused = paused
        guard !paused, isReady, !isClosed else { return }
        guard drainFrames() else { return }
        receive()
    }

    /// Hands out every whole frame in the buffer. False when the link
    /// carried something that is not a frame, which closes it.
    private func drainFrames() -> Bool {
        var offset = 0
        defer {
            if offset > 0 {
                buffer.removeFirst(offset)
            }
        }
        while !isReceivePaused, buffer.count - offset >= IOWire.headerByteCount {
            let flags = buffer[offset + RemoteFrameCompression.flagsOffset]
            let isCompressed = flags == RemoteFrameCompression.compressedFlag
            guard flags == 0 || (isCompressed && acceptsCompressedInput) else {
                close(reason: "unexpected frame flags \(flags)")
                return false
            }
            let header = buffer.withUnsafeBytes { bytes in
                IOWire.decodeHeader(UnsafeRawBufferPointer(rebasing: bytes[offset...]))
            }
            guard let header else {
                close(reason: "unreadable frame header")
                return false
            }
            guard header.payloadByteCount <= maximumPayloadByteCount else {
                close(reason: "a \(header.payloadByteCount)-byte frame, over the \(maximumPayloadByteCount) allowed")
                return false
            }
            let end = offset + IOWire.headerByteCount + header.payloadByteCount
            guard buffer.count >= end else { break }
            var plainByteCount = header.payloadByteCount
            if isCompressed, decodeScratch == nil {
                decodeScratch = RemoteFrameCompression.makeDecodeScratch()
            }
            let object = buffer.withUnsafeBytes { bytes -> xpc_object_t? in
                let payload = UnsafeRawBufferPointer(rebasing: bytes[(offset + IOWire.headerByteCount) ..< end])
                guard isCompressed else { return IOCodec.decode(payload) }
                guard let plain = RemoteFrameCompression.decompress(
                    payload,
                    limit: maximumPayloadByteCount,
                    scratch: decodeScratch,
                ) else {
                    return nil
                }
                plainByteCount = plain.count
                return plain.withUnsafeBytes { IOCodec.decode($0) }
            }
            receivedByteCount += UInt64(IOWire.headerByteCount + plainByteCount)
            offset = end
            guard let object else {
                close(reason: "undecodable frame payload")
                return false
            }
            onFrame?(header, object)
            if isClosed {
                return false
            }
        }
        return true
    }

    /// False when the object could not be encoded or the link is gone.
    @discardableResult
    func send(_ kind: IOWire.Kind, tag: UInt64, object: xpc_object_t) -> Bool {
        guard !isClosed, !isDraining else { return false }
        var payload: [UInt8] = []
        guard IOCodec.encode(object, into: &payload), payload.count <= IOWire.maximumPayloadByteCount else {
            return false
        }
        var compressed: [UInt8]?
        if compressesOutput, payload.count >= RemoteFrameCompression.minimumByteCount {
            if plainFramesAfterMiss > 0 {
                plainFramesAfterMiss -= 1
            } else {
                compressed = RemoteFrameCompression.frame(kind: kind, tag: tag, payload: payload)
                // One small frame of escapes that will not pack says
                // little about the stream; a large one does.
                if compressed == nil, payload.count >= RemoteFrameCompression.missByteCount {
                    plainFramesAfterMiss = RemoteFrameCompression.plainFramesAfterMiss
                }
            }
        }
        let frame = compressed ?? {
            var frame: [UInt8] = []
            frame.reserveCapacity(IOWire.headerByteCount + payload.count)
            IOWire.appendHeader(
                IOWire.Header(kind: kind, peer: 0, tag: tag, payloadByteCount: payload.count),
                to: &frame,
            )
            frame.append(contentsOf: payload)
            return frame
        }()
        let count = frame.count
        sentByteCount += UInt64(IOWire.headerByteCount + payload.count)
        pendingByteCount += count
        onPendingChange?(pendingByteCount)
        connection.send(content: Data(frame), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            pendingByteCount -= count
            onPendingChange?(pendingByteCount)
            if let error {
                close(reason: "send: \(error)")
            } else if isDraining, pendingByteCount == 0 {
                close(reason: "flushed")
            }
        })
        return true
    }

    /// Sends a reply-less `ping` receipt to advance the host's link window,
    /// at the spacing `RemoteOutputWindow` sets out and naming it, so a 1.7
    /// host sizes the window to the path; a 1.6 host reads only `received`.
    /// Call it as each frame is handed out: the receipt then names the end
    /// of the frame that just arrived, which times the round trip.
    func acknowledgeReceived() {
        let unacknowledged = receivedByteCount - acknowledgedByteCount
        let now = DispatchTime.now().uptimeNanoseconds
        guard unacknowledged >= RemoteOutputWindow.receiptByteCount
            || (unacknowledged >= RemoteOutputWindow.receiptMinimumByteCount
                && now &- acknowledgedAt >= RemoteOutputWindow.receiptInterval)
        else { return }
        acknowledgedByteCount = receivedByteCount
        acknowledgedAt = now
        let receipt = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(receipt, iGhostVTWireKey.version, iGhostVTProtocol.version)
        xpc_dictionary_set_uint64(receipt, iGhostVTWireKey.operation, iGhostVTOperation.ping.rawValue)
        xpc_dictionary_set_uint64(receipt, iGhostVTWireKey.received, receivedByteCount)
        xpc_dictionary_set_uint64(receipt, iGhostVTWireKey.receiptByteCount, RemoteOutputWindow.receiptByteCount)
        send(.request, tag: 0, object: receipt)
    }

    /// Drains pending sends before cancelling (or after `timeout`) so final frames like detach/close leave.
    func closeWhenFlushed(timeout: TimeInterval = 2) {
        guard !isClosed, !isDraining else { return }
        guard isReady, pendingByteCount > 0 else {
            close(reason: "closed")
            return
        }
        isDraining = true
        retainedWhileDraining = self
        onFrame = nil
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.close(reason: "flush timed out")
        }
    }

    func close(reason: String) {
        guard !isClosed else { return }
        isClosed = true
        retainedWhileDraining = nil
        decodeScratch?.deallocate()
        decodeScratch = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        let onClosed = onClosed
        self.onClosed = nil
        onFrame = nil
        onReady = nil
        onClosed?(reason)
    }
}

/// Per-frame LZFSE compression (host-to-device only; device keystrokes are never compressed).
/// Sets header padding byte `flagsOffset` = 1 and prefixes the uncompressed u32 length.
/// Stateless per frame (no cross-frame dictionary) and skips frames under `minimumByteCount`.
enum RemoteFrameCompression {
    /// What a device's hello offers in `iGhostVTWireKey.compression`.
    static let algorithm: UInt64 = 1
    static let flagsOffset = 5
    static let compressedFlag: UInt8 = 1
    /// The sender's threshold only: a reader takes any length, so a later
    /// patch that compresses smaller frames still reads on this one.
    static let minimumByteCount = 1024
    static let plainFramesAfterMiss = 32
    /// The smallest frame whose failing to pack sends the next ones plain.
    static let missByteCount = 8 * 1024
    private static let lengthByteCount = 4

    /// Shared ~680 KB LZFSE encoder scratch; concurrent frames fall back to per-call allocation.
    private static let scratchLock = NSLock()
    private nonisolated(unsafe) static let scratch = UnsafeMutableRawPointer.allocate(
        byteCount: compression_encode_scratch_buffer_size(COMPRESSION_LZFSE),
        alignment: 16,
    )

    /// The device's offer, on its hello.
    static func offer(in hello: xpc_object_t) {
        xpc_dictionary_set_uint64(hello, iGhostVTWireKey.compression, algorithm)
    }

    /// The host's reading of a hello: whether to compress for this device.
    static func isOffered(in hello: xpc_object_t) -> Bool {
        xpc_dictionary_get_uint64(hello, iGhostVTWireKey.compression) == algorithm
    }

    /// A whole compressed frame — header, plain length, LZFSE — encoded in
    /// place, or nil when it would save less than an eighth.
    static func frame(kind: IOWire.Kind, tag: UInt64, payload: [UInt8]) -> [UInt8]? {
        guard !payload.isEmpty, payload.count <= Int(UInt32.max) else { return nil }
        let prefix = IOWire.headerByteCount + lengthByteCount
        let capacity = payload.count - payload.count / 8
        let frame = [UInt8](unsafeUninitializedCapacity: prefix + capacity) { buffer, count in
            count = 0
            guard let base = buffer.baseAddress else { return }
            let usesScratch = scratchLock.try()
            defer {
                if usesScratch {
                    scratchLock.unlock()
                }
            }
            let written = payload.withUnsafeBufferPointer { source in
                compression_encode_buffer(
                    base + prefix, capacity,
                    source.baseAddress!, source.count,
                    usesScratch ? scratch : nil, COMPRESSION_LZFSE,
                )
            }
            guard written > 0 else { return }
            var header: [UInt8] = []
            IOWire.appendHeader(
                IOWire.Header(kind: kind, peer: 0, tag: tag, payloadByteCount: lengthByteCount + written),
                to: &header,
            )
            header[flagsOffset] = compressedFlag
            IOWire.appendUInt32(UInt32(payload.count), to: &header)
            for (index, byte) in header.enumerated() {
                (base + index).initialize(to: byte)
            }
            count = prefix + written
        }
        return frame.isEmpty ? nil : frame
    }

    /// Decompresses a payload, rejecting declared lengths over `limit` before allocating and verifying exact output size.
    static func decompress(
        _ body: UnsafeRawBufferPointer,
        limit: Int,
        scratch: UnsafeMutableRawPointer? = nil,
    ) -> [UInt8]? {
        guard body.count > lengthByteCount else { return nil }
        let length = Int(IOWire.loadUInt32(body, at: 0))
        guard length > 0, length <= limit else { return nil }
        let source = UnsafeRawBufferPointer(rebasing: body[lengthByteCount...])
        var written = 0
        // One byte to spare, so a body that holds more than it says fills
        // it and is caught.
        let plain = [UInt8](unsafeUninitializedCapacity: length + 1) { destination, count in
            written = compression_decode_buffer(
                destination.baseAddress!, destination.count,
                source.baseAddress!.assumingMemoryBound(to: UInt8.self), source.count,
                scratch, COMPRESSION_LZFSE,
            )
            count = written == length ? length : 0
        }
        guard written == length else { return nil }
        return plain
    }

    /// The decoder's scratch, for a link to keep while it reads compressed
    /// frames: without one, LZFSE allocates its own on every frame.
    static func makeDecodeScratch() -> UnsafeMutableRawPointer {
        UnsafeMutableRawPointer.allocate(
            byteCount: compression_decode_scratch_buffer_size(COMPRESSION_LZFSE),
            alignment: 16,
        )
    }
}
