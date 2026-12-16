import Foundation

/// How much output a host lets one device's link hold unacknowledged: sent
/// to the device and not yet named in its receipts (`iGhostVTWireKey.received`),
/// wherever it is now — the host's send buffer, the relay, the device's
/// receive buffer. A key typed into a flood is answered behind all of it,
/// and output never crosses a round trip faster than this much per round.
///
/// 1.6 holds every link to `RemoteAccess.linkWindowByteCount`, which keeps
/// a path busy only while it holds less than that window less two receipts'
/// spacing (`linkReceiptByteCount`: one the host waits for, one the device
/// is gathering): past that — a long fast path — output crosses at a
/// mebibyte or so per round trip, however fast the path, and a flood takes
/// as long to drain behind a key. A 1.7 device names its spacing in each
/// receipt (`iGhostVTWireKey.receiptByteCount`), and its link widens to
/// what the path holds — its recent delivery rate × the shortest
/// round trip — and those two receipts more, never past `maximumByteCount`.
/// It never narrows below 1.6's: a path that 1.6's window already keeps
/// busy holds no more output than it did, and every device acknowledges
/// as 1.6's did, so a 1.6 host sees nothing new either.
///
/// Rates count only while output is held back (a link that is not full
/// says nothing about the path), receipt to receipt, over the time the
/// bytes took to send as well as to acknowledge; the path's rate is the
/// middle of the last ten rounds' upper quartiles, so receipts that arrive
/// bunched — a device that stalls, a jittery way back — do not read as a
/// faster path, and a link whose receipts come further apart than ten
/// rounds — a path that slowed — is back to 1.6's window. Round trips
/// come from receipts — a device acknowledges as frames arrive, so the time
/// since the last frame a receipt covers was sent is one round trip, less
/// what it waited behind the frames sent with it — and only the shortest
/// counts, so the queue a wider window builds never widens it further.
///
/// Times are uptime nanoseconds. Only `RemoteClient` (`ighostvtd-remote`)
/// keeps one, on its queue; the bytes it lets out sit in the kernel, the
/// relay and the device, never in that process, whose own buffer stays
/// bounded by its pending band.
struct RemoteOutputWindow {
    static let maximumByteCount: UInt64 = 8 << 20
    /// A path must need a receipt's spacing past 1.6's window before the
    /// window widens: where 1.6's keeps a path busy, its own queue already
    /// lengthens the shortest round trip, and the estimate's noise on top
    /// must not widen it.
    private static let growthMarginByteCount = RemoteAccess.linkReceiptByteCount
    /// Rounds held back, of the last ten, before the window widens.
    private static let settlingRoundCount = 4
    /// Sends and receipts recorded within `grain` of each other share an
    /// entry; past this many, every new one joins the last.
    private static let recordLimit = 1024

    /// The spacing the device's receipts name; nil — a 1.6 device — keeps
    /// 1.6's window.
    private(set) var receiptByteCount: UInt64?
    private var target = RemoteAccess.linkWindowByteCount
    /// The receipts so far reach this far into the stream.
    private var acknowledged: UInt64 = 0

    /// Frames sent: the stretch of the stream each carried, and when, in
    /// order; `sendsStart` is the first not yet acknowledged.
    private var sends: [(start: UInt64, end: UInt64, at: UInt64)] = []
    private var sendsStart = 0
    private var sentTotal: UInt64 = 0
    /// The last receipt, and when the last frame it covers was sent.
    private var lastReceipt: (received: UInt64, at: UInt64, sentAt: UInt64)?
    /// Delivery rates (bytes a second) receipt to receipt, by round.
    private var rates: [(at: UInt64, samples: [Double])] = []
    private var shortestRoundTrip: UInt64?
    /// The host held output back since the last receipt.
    private var wasHeldBack = false

    /// Output stops above this many unacknowledged bytes,
    var byteCount: UInt64 {
        receiptByteCount == nil ? RemoteAccess.linkWindowByteCount : target
    }

    /// and flows again below this many — a receipt's worth less, as 1.6's.
    var resumeBelowByteCount: UInt64 {
        byteCount - (receiptByteCount ?? RemoteAccess.linkReceiptByteCount)
    }

    /// The path's rate: the middle of the last ten rounds' upper-quartile
    /// rates. A receipt that came late or early moves its own rate and the
    /// next, not a round's quartile, and a round that bunched moves no more
    /// than itself.
    private var pathRate: Double? {
        let rounds = roundRates
        return rounds.isEmpty ? nil : rounds[rounds.count / 2]
    }

    /// The fastest of them: what a burst drains at, while 1.6's window
    /// keeps the path from showing more than its own rate in most rounds.
    private var burstRate: Double? {
        roundRates.last
    }

    private var roundRates: [Double] {
        rates.map { $0.samples.sorted()[($0.samples.count - 1) * 3 / 4] }.sorted()
    }

    /// A round of delivery rates.
    private var round: UInt64 {
        max(shortestRoundTrip ?? 0, 100_000_000)
    }

    /// A millisecond, or a 128th of a round: a link keeps a few hundred
    /// entries, however long its round trip.
    private var grain: UInt64 {
        max(1_000_000, round / 128)
    }

    /// The stream reached `total` bytes; a call that adds nothing (a send
    /// completing) is ignored.
    mutating func noteSent(total: UInt64, now: UInt64) {
        guard total > sentTotal else { return }
        // Output after ten rounds without holding any back starts from
        // 1.6's window and measures the path afresh: the one it was sized
        // for may be gone, and a shortest round trip that is never
        // measured again only ever shrinks.
        if let last = rates.last, now &- last.at > 10 * round {
            rates.removeAll()
            shortestRoundTrip = nil
            lastReceipt = nil
            target = RemoteAccess.linkWindowByteCount
        }
        if let last = sends.last, now &- last.at < grain || sends.count - sendsStart >= Self.recordLimit {
            sends[sends.count - 1].end = total
        } else {
            sends.append((sentTotal, total, now))
        }
        sentTotal = total
    }

    /// The host stopped taking output for this link.
    mutating func noteHeldBack() {
        wasHeldBack = true
    }

    /// A receipt for `received` bytes, naming its `spacing` or not, came
    /// while the stream stood at `sent`; `isHeldBack`: output is held back now.
    mutating func noteReceipt(_ received: UInt64, spacing: UInt64?, sent: UInt64, now: UInt64, isHeldBack: Bool) {
        let isLimited = wasHeldBack || isHeldBack
        wasHeldBack = false
        // A receipt is never ahead of what was sent, and never behind an
        // earlier one: either says nothing about the path.
        guard received > acknowledged, received <= sent else { return }
        acknowledged = received
        let send = lastSend(upTo: received)
        if receiptByteCount == nil {
            // A device acknowledges at one spacing for the link's life.
            guard let spacing, spacing > 0 else { return }
            receiptByteCount = min(spacing, RemoteAccess.linkReceiptByteCount)
        }
        guard let receiptByteCount, let (sentAt, ahead) = send else { return }
        // The frame waited behind those sent with it, at the path's rate:
        // once a round of that is known, the rest is the round trip.
        if rates.count >= 2, let rate = burstRate {
            let roundTrip = now &- sentAt
            let queued = UInt64(Double(ahead) / rate * 1e9)
            shortestRoundTrip = min(shortestRoundTrip ?? .max, roundTrip - min(queued, roundTrip / 2))
        }
        let span = round
        let sample = deliveryRate(to: received, at: now, sentAt: sentAt)
        guard isLimited else { return }
        rates.removeAll { now &- $0.at > 10 * span }
        if let sample {
            if let last = rates.last, now &- last.at < span {
                rates[rates.count - 1].samples.append(sample)
            } else {
                rates.append((now, [sample]))
            }
        }
        // The first round's receipts each wait behind the burst a link
        // opens with; a few rounds in, one has crossed the path alone. A
        // link with fewer recent rounds than that — receipts now further
        // apart than ten rounds — is sized as 1.6's until it has them.
        guard rates.count >= Self.settlingRoundCount,
              let roundTrip = shortestRoundTrip,
              let rate = pathRate
        else {
            target = RemoteAccess.linkWindowByteCount
            return
        }
        let sized = UInt64(rate * Double(roundTrip) / 1e9) + 2 * receiptByteCount
        target = sized > RemoteAccess.linkWindowByteCount + Self.growthMarginByteCount
            ? min(sized, Self.maximumByteCount) : RemoteAccess.linkWindowByteCount
    }

    /// When the last frame that `received` reaches into was sent, and how
    /// many bytes went out ahead of it at once (within `grain`), dropping
    /// the entries it acknowledges.
    private mutating func lastSend(upTo received: UInt64) -> (at: UInt64, ahead: UInt64)? {
        var covered: (start: UInt64, end: UInt64, at: UInt64)?
        while sendsStart < sends.count, sends[sendsStart].end <= received {
            covered = sends[sendsStart]
            sendsStart += 1
        }
        if sendsStart > Self.recordLimit, sendsStart * 2 > sends.count {
            sends.removeFirst(sendsStart)
            sendsStart = 0
        }
        let send = covered.flatMap { $0.end == received ? $0 : nil }
            ?? (sendsStart < sends.count && sends[sendsStart].start < received ? sends[sendsStart] : covered)
        return send.map { ($0.at, received - min($0.start, received)) }
    }

    /// Bytes a second since the last receipt, over the longer of the time
    /// they took to acknowledge and to send: receipts that come bunched —
    /// a device that stalled — acknowledge bytes sent a while apart.
    private mutating func deliveryRate(to received: UInt64, at now: UInt64, sentAt: UInt64) -> Double? {
        defer { lastReceipt = (received, now, sentAt) }
        guard let from = lastReceipt else { return nil }
        let elapsed = max(now &- from.at, sentAt &- from.sentAt)
        guard elapsed >= grain else { return nil }
        return Double(received - from.received) * 1e9 / Double(elapsed)
    }
}
