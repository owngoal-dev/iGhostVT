#if canImport(TmuxControl)
    import Foundation
    import TmuxControl

    /// Separates tmux -CC's DCS from the shell, before either feeds Ghostty.
    struct TmuxControlFraming {
        enum Piece {
            case shell(Data)
            case begin
            case control(Data)
            case end
        }

        private static let start = Data([0x1b, 0x50, 0x31, 0x30, 0x30, 0x30, 0x70])
        private static let end = Data([0x1b, 0x5c])
        private(set) var isInControlMode = false
        private var partialMarker = Data()
        private var linePrefix = Data()
        private var openGuard: [UInt64]?
        private var awaitingTerminator = false

        mutating func consume(_ chunk: Data, emit: (Piece) -> Void) {
            var data = chunk
            if !partialMarker.isEmpty {
                data = partialMarker + data
                partialMarker.removeAll(keepingCapacity: true)
            }
            var position = data.startIndex
            while position < data.endIndex {
                let rest = data[position...]
                if isInControlMode {
                    let controlStart = position
                    while position < data.endIndex {
                        if awaitingTerminator, data[position] == Self.end[0] {
                            if position + 1 == data.endIndex {
                                partialMarker = Self.end.prefix(1)
                                emitControl(data[controlStart..<position], emit: emit)
                                return
                            }
                            if data[position + 1] == Self.end[1] {
                                break
                            }
                        }
                        awaitingTerminator = false

                        let newline = data[position...].firstIndex(of: 0x0a)
                        let lineEnd = newline ?? data.endIndex
                        // A guard is at most three decimal 64-bit integers.
                        // Long pane output and exit reasons need only a prefix.
                        linePrefix.append(contentsOf: data[position..<lineEnd].prefix(96 - linePrefix.count))
                        position = lineEnd
                        if newline != nil {
                            finishControlLine()
                            position += 1
                        }
                    }

                    emitControl(data[controlStart..<position], emit: emit)
                    if position < data.endIndex {
                        isInControlMode = false
                        awaitingTerminator = false
                        emit(.end)
                        position += Self.end.count
                    }
                } else {
                    if let opening = data.range(of: Self.start, in: rest.startIndex..<rest.endIndex) {
                        if !rest[..<opening.lowerBound].isEmpty {
                            emit(.shell(Data(rest[..<opening.lowerBound])))
                        }
                        isInControlMode = true
                        linePrefix.removeAll(keepingCapacity: true)
                        openGuard = nil
                        emit(.begin)
                        position = opening.upperBound
                    } else {
                        let maxPrefix = min(rest.count, Self.start.count - 1)
                        let length = (0...maxPrefix).reversed().first { length in
                            rest.suffix(length).elementsEqual(Self.start.prefix(length))
                        } ?? 0
                        partialMarker = Data(rest.suffix(length))
                        if rest.count > length {
                            emit(.shell(Data(rest.dropLast(length))))
                        }
                        return
                    }
                }
            }
        }

        private mutating func finishControlLine() {
            defer { linePrefix.removeAll(keepingCapacity: true) }
            let line = linePrefix.last == 0x0d ? linePrefix.dropLast() : linePrefix[...]
            awaitingTerminator = false
            if let openGuard {
                if guardFields(in: line, after: "%end ") == openGuard
                    || guardFields(in: line, after: "%error ") == openGuard
                {
                    self.openGuard = nil
                }
            } else if line.elementsEqual("%exit".utf8) || line.starts(with: "%exit ".utf8) {
                awaitingTerminator = true
            } else {
                openGuard = guardFields(in: line, after: "%begin ")
            }
        }

        private func guardFields(in line: Data, after prefix: String) -> [UInt64]? {
            guard line.starts(with: prefix.utf8) else { return nil }
            let fields = line.dropFirst(prefix.utf8.count).split(separator: 0x20, omittingEmptySubsequences: false)
            let values = fields.compactMap { UInt64(String(decoding: $0, as: UTF8.self)) }
            return fields.count == 3 && values.count == 3 ? values : nil
        }

        private func emitControl(_ bytes: Data, emit: (Piece) -> Void) {
            if !bytes.isEmpty { emit(.control(Data(bytes))) }
        }
    }

    /// One pending main-actor delivery at a time. The transport stops
    /// reading while the controller's queue is above the high-water mark.
    final class TmuxControlStream: @unchecked Sendable {
        enum Event {
            case begin
            case bytes(Data)
            case end
        }

        let id = UUID()
        private let lock = NSLock()
        private var framing = TmuxControlFraming()
        private var queue: [Event] = []
        private var queuedBytes = 0
        private var deliveryScheduled = false
        private var paused = false
        private var invalidated = false
        private let setActive: @Sendable (UUID, Bool) -> Void
        private let setPaused: @Sendable (UUID, Bool) -> Void
        private let drain: @MainActor (UUID, [Event]) -> Void

        init(
            setActive: @escaping @Sendable (UUID, Bool) -> Void,
            setPaused: @escaping @Sendable (UUID, Bool) -> Void,
            drain: @escaping @MainActor (UUID, [Event]) -> Void,
        ) {
            self.setActive = setActive
            self.setPaused = setPaused
            self.drain = drain
        }

        func consume(_ data: Data) -> [Data] {
            lock.withLock {
                guard !invalidated else { return [] }
                var shell: [Data] = []
                // Process into a local list to keep the framer's mutation
                // disjoint from the queue's mutation.
                var pieces: [TmuxControlFraming.Piece] = []
                framing.consume(data) { pieces.append($0) }
                for piece in pieces {
                    switch piece {
                    case let .shell(bytes):
                        shell.append(bytes)
                    case .begin:
                        setActive(id, true)
                        queue.append(.begin)
                    case let .control(bytes):
                        queuedBytes += bytes.count
                        queue.append(.bytes(bytes))
                    case .end:
                        setActive(id, false)
                        queue.append(.end)
                    }
                }
                if !paused, queuedBytes >= 256 * 1024 {
                    paused = true
                    setPaused(id, true)
                }
                scheduleDelivery()
                return shell
            }
        }

        func invalidate() {
            lock.withLock {
                invalidated = true
                clearFraming()
            }
        }

        func resetForNewSession() {
            lock.withLock {
                guard !invalidated else { return }
                let hadControl = framing.isInControlMode || !queue.isEmpty
                clearFraming()
                if hadControl {
                    queue.append(.end)
                    scheduleDelivery()
                }
            }
        }

        private func clearFraming() {
            framing = TmuxControlFraming()
            queue.removeAll()
            queuedBytes = 0
            setActive(id, false)
            if paused {
                paused = false
                setPaused(id, false)
            }
        }

        private func scheduleDelivery() {
            if !deliveryScheduled, !queue.isEmpty {
                deliveryScheduled = true
                DispatchQueue.main.async { [weak self] in self?.deliver() }
            }
        }

        @MainActor private func deliver() {
            let pending = lock.withLock {
                let pending = queue
                queue = []
                queuedBytes = 0
                deliveryScheduled = false
                return pending
            }
            if !pending.isEmpty {
                drain(id, pending)
            }
            lock.withLock {
                if paused, queuedBytes < 128 * 1024 {
                    paused = false
                    setPaused(id, false)
                }
            }
        }
    }

    final class TmuxControlParser {
        enum Event {
            case output(pane: UInt64, Data)
            case reply(isCommand: Bool, failed: Bool, String)
            case attached
            case windowsChanged(layoutOf: UInt64?)
            case exited(reason: String)
            case diagnostic(String)
            case paused(pane: UInt64)
        }

        private let parser: OpaquePointer

        init() {
            parser = igvtm_create()
        }

        deinit {
            igvtm_destroy(parser)
        }

        func consume(_ bytes: Data, emit: (Event) -> Void) -> Bool {
            let succeeded = bytes.withUnsafeBytes { buffer in
                igvtm_feed(parser, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count)
            }
            guard succeeded else { return false }
            var event = IGVTmEvent()
            while igvtm_next(parser, &event) {
                switch Int(event.kind) {
                case IGVTmScreen:
                    let payload = event.length == 0 ? Data() : Data(bytes: event.bytes, count: event.length)
                    emit(.output(pane: event.id, payload))
                case IGVTmReply:
                    let payload = UnsafeBufferPointer(start: event.bytes, count: event.length)
                    emit(.reply(isCommand: event.flags & 1 != 0, failed: event.failed, String(decoding: payload, as: UTF8.self)))
                case IGVTmAttached:
                    emit(.attached)
                case IGVTmWindowsChanged:
                    emit(.windowsChanged(layoutOf: event.flags == 1 ? event.id : nil))
                case IGVTmExited:
                    let payload = UnsafeBufferPointer(start: event.bytes, count: event.length)
                    emit(.exited(reason: String(decoding: payload, as: UTF8.self)))
                case IGVTmDiagnostic:
                    let payload = UnsafeBufferPointer(start: event.bytes, count: event.length)
                    emit(.diagnostic(String(decoding: payload, as: UTF8.self)))
                case IGVTmPaused:
                    emit(.paused(pane: event.id))
                default:
                    break
                }
            }
            return true
        }
    }
#endif
