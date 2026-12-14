import Foundation

/// How much output a host lets one device's link hold unacknowledged: sent
/// to the device and not yet named in its receipts (`iGhostVTWireKey.received`),
/// wherever it is now — the host's send buffer, the relay, the device's
/// receive buffer. A key typed into a flood is answered behind all of it.
///
/// 1.6 holds every link to `RemoteAccess.linkWindowByteCount`, sized for a
/// receipt every `linkReceiptByteCount`: seconds of queued output on a slow
/// path, and at most a mebibyte per round trip on a long fast one. A device
/// whose receipts name their spacing (`iGhostVTWireKey.receiptByteCount`,
/// 1.7) acknowledges often enough for a window sized to the path instead:
/// twice what the path holds — the fastest delivery rate of the last
/// `probeInterval` times the shortest round trip — and one receipt's
/// spacing more, between `minimumByteCount` and `maximumByteCount`. It
/// starts at 1.6's size, and changes only while output is held back: a link
/// that is not full says nothing about the path.
///
/// Round trips come from receipts — a receipt is sent as the frame that
/// ends where it says arrives, so the time since that frame was sent is one
/// round trip. The shortest is looked for again after every
/// `probeInterval` of output held back without it: the window drops to half
/// what the path held at the latest rate until what is in flight fits, and
/// the round trip of the first frame sent after that is taken for the
/// path's, longer than before or not. A queue that is the link's own has
/// emptied by then; one that is not (another download through the same
/// router, a longer route) has not, and is sized for rather than shrunk
/// away from. Each probe costs about half a round trip's worth of output,
/// so the interval grows with the round trip: a few percent at most.
///
/// Times are uptime nanoseconds. Only `RemoteClient` (`ighostvtd-remote`)
/// keeps one, on its queue; the bytes it counts sit in the kernel, the relay
/// and the device, never in that process, whose own buffer stays bounded by
/// its pending band.
struct RemoteOutputWindow {
    static let minimumByteCount: UInt64 = 128 * 1024
    static let maximumByteCount: UInt64 = 8 << 20
    /// A 1.7 device's receipt spacing: a receipt once this much arrived,
    static let receiptByteCount: UInt64 = 64 * 1024
    /// or once this long passed since the last one and at least
    /// `receiptMinimumByteCount` arrived — never for a keystroke's echo.
    static let receiptInterval: UInt64 = 50_000_000
    static let receiptMinimumByteCount: UInt64 = 4 * 1024

    private static let gain = 2.0
    /// Sends and receipts recorded within `grain` of each other share an
    /// entry; past this many, every new one joins the last.
    private static let recordLimit = 1024

    /// The device's receipt spacing, once a receipt named it: the link is
    /// sized to the path from then on.
    private(set) var receiptByteCount: UInt64?
    /// A receipt that named no spacing came first: a 1.6 device, whose
    /// window never moves and for which nothing is recorded.
    private var isFixed = false
    private var target = RemoteAccess.linkWindowByteCount
    /// The receipts so far reach this far into the stream.
    private var acknowledged: UInt64 = 0

    /// Frames sent, from the first byte — the device's first receipt times
    /// them while the path is still empty: where the stream ended after
    /// each, and when, in order; `sendsStart` is the first not yet
    /// acknowledged.
    private var sends: [(end: UInt64, at: UInt64)] = []
    private var sendsStart = 0
    /// Receipts, oldest first from `receiptsStart`: the newest one at least
    /// a round trip old is where a delivery rate is measured from.
    private var receipts: [(received: UInt64, at: UInt64)] = []
    private var receiptsStart = 0
    /// The fastest delivery rate (bytes a second) of each recent round.
    private var rates: [(at: UInt64, rate: Double)] = []
    private var shortestRoundTrip: UInt64?
    /// Time spent held back since the shortest round trip was last seen:
    /// a probe is due past `probeInterval`. An idle link earns none.
    private var heldBackSinceShortest: UInt64 = 0
    private var lastReceiptAt: UInt64 = 0
    /// The host held output back since the last receipt.
    private var wasHeldBack = false
    private var probeStartedAt: UInt64?
    /// The probe's window, set as it starts.
    private var probeByteCount: UInt64 = 0
    /// The delivery rate last measured, whether or not output was held back.
    private var latestRate: Double?
    /// Where the stream stood when what was in flight first fitted the
    /// probe's window: a frame past it found the path's queue drained.
    private var probeDrainedAt: UInt64?

    /// Output stops above this many unacknowledged bytes,
    var byteCount: UInt64 {
        probeStartedAt == nil ? target : probeByteCount
    }

    /// and flows again below this many — 1.6's band exactly for a 1.6 device.
    var resumeBelowByteCount: UInt64 {
        guard receiptByteCount != nil else {
            return RemoteAccess.linkWindowByteCount - RemoteAccess.linkReceiptByteCount
        }
        return byteCount - byteCount / 4
    }

    private var minimumByteCount: UInt64 {
        max(Self.minimumByteCount, 2 * (receiptByteCount ?? 0))
    }

    /// A millisecond, or a 128th of the round trip: a link keeps a few
    /// hundred entries, however long its round trip.
    private var grain: UInt64 {
        max(1_000_000, (shortestRoundTrip ?? 0) / 128)
    }

    /// Ten seconds, or 40 round trips up to 30 s.
    private var probeInterval: UInt64 {
        min(max(10_000_000_000, 40 * (shortestRoundTrip ?? 0)), 30_000_000_000)
    }

    private var fastestRate: Double? {
        rates.map(\.rate).max()
    }

    /// What the path holds: the fastest recent rate over the shortest round trip.
    private var pathByteCount: UInt64? {
        guard let roundTrip = shortestRoundTrip, let rate = fastestRate else { return nil }
        return UInt64(min(rate * Double(roundTrip) / 1e9, Double(Self.maximumByteCount)))
    }

    /// The stream reached `total` bytes; a call that adds nothing (a send
    /// completing) is ignored. Only for a device that sends receipts.
    mutating func noteSent(total: UInt64, now: UInt64) {
        guard !isFixed, total > (sends.last?.end ?? acknowledged) else { return }
        if let last = sends.last, now &- last.at < grain || sends.count - sendsStart >= Self.recordLimit {
            sends[sends.count - 1].end = total
        } else {
            sends.append((total, now))
        }
    }

    /// The host stopped taking output for this link.
    mutating func noteHeldBack() {
        wasHeldBack = true
    }

    /// A receipt for `received` bytes, naming its `spacing` or not, came
    /// while the stream stood at `sent`; `isHeldBack`: output is held back now.
    mutating func noteReceipt(_ received: UInt64, spacing: UInt64?, sent: UInt64, now: UInt64, isHeldBack: Bool) {
        guard !isFixed else { return }
        if receiptByteCount == nil {
            guard let spacing, spacing > 0 else {
                isFixed = true
                sends = []
                sendsStart = 0
                return
            }
            receiptByteCount = min(spacing, RemoteAccess.linkReceiptByteCount)
        }
        guard let receiptByteCount else { return }
        let isLimited = wasHeldBack || isHeldBack
        wasHeldBack = false
        // A receipt is never ahead of what was sent, and never behind an
        // earlier one: either says nothing about the path.
        guard received > acknowledged, received <= sent else { return }
        acknowledged = received
        let sinceLastReceipt = now &- lastReceiptAt
        lastReceiptAt = now
        if isLimited {
            heldBackSinceShortest += min(sinceLastReceipt, 1_000_000_000)
        }
        let roundTrip = roundTrip(to: received, now: now)
        if let roundTrip, roundTrip <= shortestRoundTrip ?? .max {
            shortestRoundTrip = roundTrip
            heldBackSinceShortest = 0
        }
        if let rate = deliveryRate(to: received, now: now) {
            latestRate = rate
            if isLimited {
                note(rate: rate, now: now)
            }
        }
        updateProbe(received: received, sent: sent, roundTrip: roundTrip, now: now, isLimited: isLimited)
        guard isLimited, probeStartedAt == nil, let pathByteCount else { return }
        let sized = UInt64(Self.gain * Double(pathByteCount)) + receiptByteCount
        target = min(max(sized, minimumByteCount), Self.maximumByteCount)
    }

    /// Since the frame that ended at `received` was sent; it may share its
    /// entry with frames sent up to `grain` later.
    private mutating func roundTrip(to received: UInt64, now: UInt64) -> UInt64? {
        var ended: (end: UInt64, at: UInt64)?
        while sendsStart < sends.count, sends[sendsStart].end <= received {
            ended = sends[sendsStart]
            sendsStart += 1
        }
        if sendsStart > Self.recordLimit, sendsStart * 2 > sends.count {
            sends.removeFirst(sendsStart)
            sendsStart = 0
        }
        if let ended, ended.end == received {
            return now &- ended.at
        }
        return sendsStart < sends.count ? now &- sends[sendsStart].at : nil
    }

    /// Bytes a second since the newest receipt at least a round trip old.
    private mutating func deliveryRate(to received: UInt64, now: UInt64) -> Double? {
        if let last = receipts.last, now &- last.at < grain || receipts.count - receiptsStart >= Self.recordLimit {
            // Close behind the last: that one stands for both.
        } else {
            receipts.append((received, now))
        }
        guard let roundTrip = shortestRoundTrip else { return nil }
        while receiptsStart + 1 < receipts.count, now &- receipts[receiptsStart + 1].at >= roundTrip {
            receiptsStart += 1
        }
        if receiptsStart > Self.recordLimit, receiptsStart * 2 > receipts.count {
            receipts.removeFirst(receiptsStart)
            receiptsStart = 0
        }
        let from = receipts[receiptsStart]
        let elapsed = now &- from.at
        guard elapsed >= roundTrip, elapsed > 0, received > from.received else { return nil }
        return Double(received - from.received) * 1e9 / Double(elapsed)
    }

    /// Keeps the fastest rate of each round (a tenth of a second at least)
    /// for `probeInterval`: as long as a stale shortest round trip may
    /// stand. Rates measured through a window sized from one are low, so
    /// they must not be all there is to size the next window from.
    private mutating func note(rate: Double, now: UInt64) {
        let round = max(shortestRoundTrip ?? 0, 100_000_000)
        if let last = rates.last, now &- last.at < round {
            rates[rates.count - 1].rate = max(last.rate, rate)
        } else {
            rates.append((now, rate))
        }
        let horizon = probeInterval
        rates.removeAll { now &- $0.at > horizon }
    }

    private mutating func updateProbe(received: UInt64, sent: UInt64, roundTrip: UInt64?, now: UInt64, isLimited: Bool) {
        guard let startedAt = probeStartedAt else {
            // Half the path at the latest rate, not the fastest: a path
            // that got slower would hold a queue at half the old one.
            if isLimited, heldBackSinceShortest >= probeInterval, let pathByteCount, let latestRate, let shortest = shortestRoundTrip {
                let latest = UInt64(min(latestRate * Double(shortest) / 1e9, Double(pathByteCount)))
                probeByteCount = min(target, max(minimumByteCount, latest / 2))
                probeStartedAt = now
            }
            return
        }
        if let drainedAt = probeDrainedAt, received > drainedAt, let roundTrip {
            // Taken unless the probe's own bytes could account for it: on a
            // path that holds less than `minimumByteCount` the probe cannot
            // drain its own queue, and the round trip is that queue's.
            if Double(roundTrip) * (fastestRate ?? 0) / 1e9 >= 2 * Double(probeByteCount) {
                shortestRoundTrip = roundTrip
            }
        } else if now &- startedAt < max(2_000_000_000, 4 * (shortestRoundTrip ?? 0)) {
            // Not drained yet, or nothing sent since: output that stopped
            // ends the probe after a few round trips anyway.
            if probeDrainedAt == nil, sent - received <= byteCount {
                probeDrainedAt = sent
            }
            return
        }
        heldBackSinceShortest = 0
        probeStartedAt = nil
        probeDrainedAt = nil
    }
}
