import Foundation

/// A device link for `RemoteOutputWindow`, in simulated time: a host that
/// always has output and holds it back the way `RemoteClient` does, a
/// bottleneck of `rate` bytes a second with room for everything queued at
/// it, `roundTrip` of propagation split evenly between the two ways, and a
/// device that sends receipts the way `RemoteFrameConnection` does — or
/// 1.6's, every 256 KiB and naming no spacing.
final class OutputWindowPath {
    var rate: Double
    var roundTrip: UInt64
    /// The host has output to send; without it the link goes idle.
    var hasOutput = true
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
    private var acknowledgedAt: UInt64 = 0
    private var receipts: [(at: UInt64, received: UInt64)] = []
    private var receiptsStart = 0
    private var hostReceived: UInt64 = 0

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
        var onlyLegacyBand: Bool
    }

    /// Runs for `seconds` and says what the device received in that time.
    @discardableResult
    func run(_ seconds: Double) -> Span {
        let end = now + UInt64(seconds * 1e9)
        let start = received
        var span = Span(throughput: 0, smallestWindow: .max, largestWindow: 0, onlyLegacyBand: true)
        while now < end {
            deliver()
            acceptReceipts()
            send()
            span.smallestWindow = min(span.smallestWindow, window.byteCount)
            span.largestWindow = max(span.largestWindow, window.byteCount)
            span.onlyLegacyBand = span.onlyLegacyBand
                && window.byteCount == RemoteAccess.linkWindowByteCount
                && window.resumeBelowByteCount == RemoteAccess.linkWindowByteCount - RemoteAccess.linkReceiptByteCount
            now += Self.step
        }
        span.throughput = Double(received - start) / seconds
        return span
    }

    private func deliver() {
        while arrivalsStart < arrivals.count, arrivals[arrivalsStart].at <= now {
            received = arrivals[arrivalsStart].end
            arrivalsStart += 1
            acknowledge()
        }
    }

    /// `RemoteFrameConnection.acknowledgeReceived`, once per frame.
    private func acknowledge() {
        let unacknowledged = received - acknowledged
        let due = isLegacyDevice
            ? unacknowledged >= RemoteAccess.linkReceiptByteCount
            : unacknowledged >= RemoteOutputWindow.receiptByteCount
            || (unacknowledged >= RemoteOutputWindow.receiptMinimumByteCount
                && now - acknowledgedAt >= RemoteOutputWindow.receiptInterval)
        guard due else { return }
        acknowledged = received
        acknowledgedAt = now
        receipts.append((now + roundTrip / 2, received))
    }

    private func acceptReceipts() {
        while receiptsStart < receipts.count, receipts[receiptsStart].at <= now {
            hostReceived = receipts[receiptsStart].received
            receiptsStart += 1
            window.noteReceipt(
                hostReceived,
                spacing: isLegacyDevice ? nil : RemoteOutputWindow.receiptByteCount,
                sent: sent,
                now: now,
                isHeldBack: isHeldBack,
            )
            updatePause()
        }
    }

    private func send() {
        while hasOutput, !isHeldBack {
            sent += Self.frameByteCount
            bottleneckFreeAt = max(bottleneckFreeAt, now) + UInt64(Double(Self.frameByteCount) / rate * 1e9)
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
