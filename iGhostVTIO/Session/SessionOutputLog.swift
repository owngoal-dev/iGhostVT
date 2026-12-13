import Foundation

/// Rolling replay buffer keeping stream offsets and trimmed `TerminalStreamTracker` state
/// for exact continuations or state-rebuilt replays.
struct SessionOutputLog {
    enum Replay {
        case continuation(Data)
        case rebuilt(Data, endsInTransfer: Bool)
    }

    let capacity: Int
    private var buffer = Data()
    private(set) var startOffset: UInt64 = 0
    private var startState = TerminalStreamTracker()

    init(capacity: Int = iGhostVTProtocol.sessionReplayByteCount) {
        self.capacity = capacity
    }

    struct Handoff: Codable {
        var startOffset: UInt64
        var buffer: Data
        var startState: Data
    }

    var handoff: Handoff {
        Handoff(
            startOffset: startOffset,
            buffer: buffer,
            startState: (try? JSONEncoder().encode(startState)) ?? Data(),
        )
    }

    init(resuming handoff: Handoff, capacity: Int = iGhostVTProtocol.sessionReplayByteCount) {
        self.capacity = capacity
        buffer = handoff.buffer
        startOffset = handoff.startOffset
        startState = Self.decodeState(handoff.startState)
    }

    private static func decodeState(_ stored: Data) -> TerminalStreamTracker {
        let decoder = JSONDecoder()
        if let state = try? decoder.decode(TerminalStreamTracker.self, from: stored) {
            return state
        }
        if let completed = fillingMissingFields(of: stored),
           let state = try? decoder.decode(TerminalStreamTracker.self, from: completed)
        {
            return state
        }
        return TerminalStreamTracker()
    }

    private static func fillingMissingFields(of stored: Data) -> Data? {
        guard let defaults = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(TerminalStreamTracker())),
              let older = try? JSONSerialization.jsonObject(with: stored)
        else { return nil }
        return try? JSONSerialization.data(withJSONObject: overlay(older, on: defaults))
    }

    private static func overlay(_ older: Any, on defaults: Any) -> Any {
        guard let older = older as? [String: Any], let defaults = defaults as? [String: Any] else { return older }
        return defaults.merging(older) { base, value in overlay(value, on: base) }
    }

    var endOffset: UInt64 {
        startOffset + UInt64(buffer.count)
    }

    /// Backing storage byte count (may reach up to 2× `capacity` before batch compaction).
    var storageByteCount: Int {
        buffer.count
    }

    /// Logical retained replay window byte count, always bounded by `capacity`.
    var retainedByteCount: Int {
        min(buffer.count, capacity)
    }

    var rawTail: Data {
        Data(buffer.suffix(capacity))
    }

    mutating func append(_ data: Data) {
        buffer.append(data)
        // Batch-copy into fresh Data at 2× capacity (`Data.removeFirst` retains full backing storage).
        guard buffer.count > 2 * capacity else { return }
        let dropped = buffer.count - capacity
        let base = Int64(truncatingIfNeeded: startOffset)
        buffer.withUnsafeBytes { bytes in
            startState.consume(UnsafeRawBufferPointer(rebasing: bytes[0 ..< dropped]), at: base)
        }
        buffer = Data(buffer.suffix(capacity))
        startOffset += UInt64(dropped)
    }

    func replay(resumingFrom offset: UInt64?) -> Replay {
        // Check bounds before subtracting to avoid overflow on untrusted client offsets.
        if let offset, offset >= startOffset, offset <= endOffset, endOffset - offset <= UInt64(capacity) {
            let skipped = Int(offset - startOffset)
            return .continuation(buffer.subdata(in: buffer.startIndex + skipped ..< buffer.endIndex))
        }
        return rebuilt()
    }

    func rebuilt() -> Replay {
        var tracker = startState
        let base = Int64(truncatingIfNeeded: startOffset)
        return buffer.withUnsafeBytes { bytes -> Replay in
            let count = bytes.count
            let windowStart = max(0, count - capacity)
            if windowStart > 0 {
                tracker.consume(UnsafeRawBufferPointer(rebasing: bytes[0 ..< windowStart]), at: base)
            }
            var start = windowStart
            while start < count, !tracker.isQuiescent {
                tracker.consume(UnsafeRawBufferPointer(rebasing: bytes[start ..< start + 1]), at: base + Int64(start))
                start += 1
            }
            let startTerminal = tracker.terminal
            guard start < count else {
                let out = startTerminal.preamble() + tracker.continuationPrefix
                return .rebuilt(Data(out), endsInTransfer: tracker.isInZmodemConversation)
            }
            tracker.beginRecording()
            tracker.consume(UnsafeRawBufferPointer(rebasing: bytes[start ..< count]), at: base + Int64(start))
            let end = base + Int64(count)
            let endsInTransfer = tracker.isInZmodemConversation
            var out = startTerminal.includingSettings(touchedBy: tracker.terminal).preamble()
            var cursor = start
            for excision in Self.merged(tracker.takeExcisions(finishingAt: end)) {
                let lower = min(count, max(cursor, Int(excision.range.lowerBound - base)))
                let upper = min(count, max(lower, Int(excision.range.upperBound - base)))
                if lower > cursor {
                    out.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[cursor ..< lower]))
                }
                out += excision.replacement
                cursor = max(cursor, upper)
            }
            if cursor < count {
                out.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[cursor ..< count]))
            }
            return .rebuilt(Data(out), endsInTransfer: endsInTransfer)
        }
    }

    private static func merged(_ excisions: [TerminalStreamTracker.Excision]) -> [TerminalStreamTracker.Excision] {
        var result: [TerminalStreamTracker.Excision] = []
        for excision in excisions.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            if let last = result.last, excision.range.lowerBound < last.range.upperBound {
                result[result.count - 1].range = last.range.lowerBound ..< max(last.range.upperBound, excision.range.upperBound)
            } else {
                result.append(excision)
            }
        }
        return result
    }
}
