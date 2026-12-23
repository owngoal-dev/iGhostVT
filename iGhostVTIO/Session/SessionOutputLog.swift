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
        var compact = self
        compact.compactToCapacity()
        return Handoff(
            startOffset: compact.startOffset,
            buffer: compact.buffer,
            startState: (try? JSONEncoder().encode(compact.startState)) ?? Data(),
        )
    }

    init(
        resuming handoff: Handoff,
        capacity: Int = iGhostVTProtocol.sessionReplayByteCount,
        onUnreadableState: () -> Void = {},
    ) {
        self.capacity = capacity
        buffer = handoff.buffer
        startOffset = handoff.startOffset
        if let state = Self.readState(handoff.startState) {
            startState = state
        } else {
            onUnreadableState()
        }
    }

    /// Nil when even a state completed with this build's defaults does not decode.
    static func readState(_ stored: Data) -> TerminalStreamTracker? {
        let decoder = JSONDecoder()
        if let state = try? decoder.decode(TerminalStreamTracker.self, from: stored) {
            return state
        }
        guard let defaults = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(TerminalStreamTracker())),
              let older = try? JSONSerialization.jsonObject(with: stored),
              let completed = try? JSONSerialization.data(withJSONObject: complete(older, like: defaults))
        else { return nil }
        return try? decoder.decode(TerminalStreamTracker.self, from: completed)
    }

    /// By stored key, a complete value of each structure a fresh tracker holds none of.
    private static let storedShapes: [String: Any] = {
        func shape(_ value: some Encodable) -> Any? {
            (try? JSONEncoder().encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        }
        return [
            "excisions": shape([TerminalStreamTracker.Excision(range: 0 ..< 0)]),
            "scrollRegion": shape(TerminalReplayState.ScrollRegion(top: 0, bottom: 0)),
            "savedCursor": shape([TerminalReplayState.Cursor()]),
        ].compactMapValues(\.self)
    }()

    private static func complete(_ older: Any, like shape: Any?) -> Any {
        if let older = older as? [String: Any] {
            let shape = shape as? [String: Any] ?? [:]
            return shape.merging(older.map { key, value in
                (key, complete(value, like: usable(shape[key]) ?? storedShapes[key]))
            }) { _, value in value }
        }
        if let older = older as? [Any] {
            let shapes = (shape as? [Any] ?? []).map(usable)
            let any = shapes.compactMap(\.self).first
            return older.enumerated().map { index, value in
                complete(value, like: (index < shapes.count ? shapes[index] : nil) ?? any)
            }
        }
        return older
    }

    private static func usable(_ shape: Any?) -> Any? {
        if let elements = shape as? [Any] {
            return elements.contains { usable($0) != nil } ? shape : nil
        }
        return shape is [String: Any] ? shape : nil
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
        compactToCapacity()
    }

    private mutating func compactToCapacity() {
        guard buffer.count > capacity else { return }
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
                result[result.count - 1].range = last.range.lowerBound
                    ..< max(last.range.upperBound, excision.range.upperBound)
            } else {
                result.append(excision)
            }
        }
        return result
    }
}
