import Foundation

/// A device link for `RemoteOutputWindow`, in simulated time: a host that
/// always has output and holds it back the way `RemoteClient` does, a
/// bottleneck of `rate` bytes a second with room for everything queued at
/// it, `roundTrip` of propagation split evenly between the two ways, and a
/// device that acknowledges the way `RemoteFrameConnection` does — every
/// 256 KiB, naming that spacing, or naming nothing, as 1.6 does.
/// Receipts may come back late by up to `receiptJitter` (in order, as over
/// TCP), and the device may stop reading for `stall` every `stallEvery`.
final class OutputWindowPath {
    var rate: Double
    var roundTrip: UInt64
    /// The host has output to send; without it the link goes idle.
    var hasOutput = true
    var receiptJitter: UInt64 = 0
    var stall: UInt64 = 0
    var stallEvery: UInt64 = 0
    /// Frames of 64 B to 16 KiB, as terminal output comes, rather than all 16 KiB.
    var variedFrames = false
    private(set) var window = RemoteOutputWindow()
    private let isLegacyDevice: Bool

    private(set) var now: UInt64 = 0
    private var sent: UInt64 = 0
    private var isHeldBack = false
    private var bottleneckFreeAt: UInt64 = 0
    private var arrivals: [(at: UInt64, end: UInt64)] = []
    private var arrivalsStart = 0
    private(set) var received: UInt64 = 0
    private var acknowledged: UInt64 = 0
    private var receipts: [(at: UInt64, received: UInt64)] = []
    private var receiptsStart = 0
    private var hostReceived: UInt64 = 0
    private var random: UInt64 = 0x9E37_79B9_7F4A_7C15

    private static let step: UInt64 = 250_000
    private static let frameByteCount: UInt64 = 16 * 1024

    init(rate: Double, roundTrip: Double, legacyDevice: Bool = false) {
        self.rate = rate
        self.roundTrip = UInt64(roundTrip * 1e9)
        isLegacyDevice = legacyDevice
    }

    /// Output the device has not acknowledged, as the host sees it.
    var inFlight: UInt64 {
        sent - hostReceived
    }

    struct Span {
        var throughput: Double
        var smallestWindow: UInt64
        var largestWindow: UInt64
        /// What a byte sent at a random moment waited behind, on average:
        /// sent and not yet read by the device.
        var queued: Double
        var onlyLegacyBand: Bool
    }

    /// Runs for `seconds` and says what the device read in that time.
    @discardableResult
    func run(_ seconds: Double) -> Span {
        let end = now + UInt64(seconds * 1e9)
        let start = received
        var span = Span(throughput: 0, smallestWindow: .max, largestWindow: 0, queued: 0, onlyLegacyBand: true)
        var queued = 0.0
        var steps = 0.0
        while now < end {
            deliver()
            acceptReceipts()
            send()
            span.smallestWindow = min(span.smallestWindow, window.byteCount)
            span.largestWindow = max(span.largestWindow, window.byteCount)
            span.onlyLegacyBand = span.onlyLegacyBand
                && window.byteCount == RemoteAccess.linkWindowByteCount
                && window.resumeBelowByteCount == RemoteAccess.linkWindowByteCount - RemoteAccess.linkReceiptByteCount
            queued += Double(sent - received)
            steps += 1
            now += Self.step
        }
        span.throughput = Double(received - start) / seconds
        span.queued = queued / steps
        return span
    }

    private var isStalled: Bool {
        stallEvery > 0 && now % stallEvery < stall
    }

    private func deliver() {
        guard !isStalled else { return }
        while arrivalsStart < arrivals.count, arrivals[arrivalsStart].at <= now {
            received = arrivals[arrivalsStart].end
            arrivalsStart += 1
            acknowledge()
        }
    }

    /// `RemoteFrameConnection.acknowledgeReceived`, once per frame read.
    private func acknowledge() {
        guard received - acknowledged >= RemoteAccess.linkReceiptByteCount else { return }
        acknowledged = received
        let late = receiptJitter == 0 ? 0 : nextRandom() % receiptJitter
        receipts.append((max(now + roundTrip / 2 + late, receipts.last?.at ?? 0), received))
    }

    private func nextRandom() -> UInt64 {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return random >> 33
    }

    private func acceptReceipts() {
        while receiptsStart < receipts.count, receipts[receiptsStart].at <= now {
            hostReceived = receipts[receiptsStart].received
            receiptsStart += 1
            window.noteReceipt(
                hostReceived,
                spacing: isLegacyDevice ? nil : RemoteAccess.linkReceiptByteCount,
                sent: sent,
                now: now,
                isHeldBack: isHeldBack,
            )
            updatePause()
        }
    }

    private func send() {
        while hasOutput, !isHeldBack {
            let frame = variedFrames ? 64 + nextRandom() % (Self.frameByteCount - 63) : Self.frameByteCount
            sent += frame
            bottleneckFreeAt = max(bottleneckFreeAt, now) + UInt64(Double(frame) / rate * 1e9)
            arrivals.append((bottleneckFreeAt + roundTrip / 2, sent))
            window.noteSent(total: sent, now: now)
            updatePause()
        }
    }

    /// `RemoteClient.updateDaemonPause`, the window's part of it.
    private func updatePause() {
        if !isHeldBack, inFlight > window.byteCount {
            isHeldBack = true
            window.noteHeldBack()
        } else if isHeldBack, inFlight < window.resumeBelowByteCount {
            isHeldBack = false
        }
    }
}
