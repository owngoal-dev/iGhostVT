#if canImport(TmuxControl)
    import Combine
    import Foundation
    import GhosttyTerminal

    @MainActor
    final class TmuxWorkspace: ObservableObject {
        typealias Grid = TmuxPaneGrid

        struct Window: Identifiable, Equatable {
            let id: UInt64
            let title: String
            let grid: Grid
            let isActive: Bool
            let panes: [PaneGeometry]
        }

        struct PaneGeometry: Identifiable, Equatable {
            let id: UInt64
            let x: Int
            let y: Int
            let columns: Int
            let rows: Int
            let isActive: Bool

            var grid: Grid { Grid(columns: columns, rows: rows) }
        }

        private struct Mount: Equatable {
            let token: UUID
            let grid: Grid
        }

        private struct Capture {
            let pane: UInt64
            let mount: Mount
            let generation: UInt64
        }

        private enum Request {
            case resize(Grid)
            case layout
            case capturePosition(Capture)
            case captureScreen(Capture, TmuxPaneSnapshot?)
            case select(UInt64)
            case focus(UInt64)
            case input(UInt64, Data)
            case resume(UInt64)
            case command(String, report: Bool)
        }

        @Published private(set) var isPresented = false
        @Published private(set) var windows: [Window] = []
        @Published private(set) var selectedWindowID: UInt64?
        @Published private(set) var errorText: String?
        @Published private(set) var failureNotice: String?
        @Published private(set) var commandResult: String?
        @Published private(set) var presentedPanes: Set<UInt64> = []
        @Published var logsProtocol = false
        var forceExit: (() -> Void)?

        var selectedWindow: Window? {
            windows.first { $0.id == selectedWindowID }
        }

        private var parser: TmuxControlParser?
        private var send: ((Data) -> Void)?
        private var pause: TmuxPaneBackpressure?
        private var attached = false
        private var startupDiagnostic: String?
        private var closing = false
        private var grid: Grid?
        private var sentGrid: Grid?
        private var needsLayout = false
        private var inFlight: Request?
        private var pending: [Request] = []
        private var pendingInputBytes = 0
        private var paneSessions: [UInt64: TmuxPaneSession] = [:]
        private var windowLocks: [UInt64: TabAttributes] = [:]
        private var selectedLockObservation: AnyCancellable?
        var onLockedTouch: (() -> Void)?
        private var mounts: [UInt64: Mount] = [:]
        private var captureGeneration: UInt64 = 0
        private var livePanes: Set<UInt64> = []
        private var customConfiguration = ""
        private var fontSize: Float?
        private var focusedPane: UInt64?
        private var logID = ""
        private var captureWait: [UInt64: String] = [:]
        private var loggedEarlyOutput: Set<UInt64> = []
        private var loggedLiveOutput: Set<UInt64> = []

        func begin(send: @escaping (Data) -> Void, backpressure: TmuxPaneBackpressure) {
            end()
            logID = String(UUID().uuidString.prefix(8))
            parser = TmuxControlParser()
            self.send = send
            pause = backpressure
            isPresented = true
            diagnose("received tmux -CC DCS start")
        }

        func end() {
            if isPresented { diagnose("control workspace ended") }
            resignPaneFocus()
            pause?.reset()
            pause = nil
            parser = nil
            send = nil
            attached = false
            startupDiagnostic = nil
            closing = false
            grid = nil
            sentGrid = nil
            needsLayout = false
            inFlight = nil
            pending.removeAll()
            pendingInputBytes = 0
            paneSessions.removeAll()
            selectedLockObservation = nil
            windowLocks.removeAll()
            mounts.removeAll()
            livePanes.removeAll()
            presentedPanes.removeAll()
            captureWait.removeAll()
            loggedEarlyOutput.removeAll()
            loggedLiveOutput.removeAll()
            focusedPane = nil
            windows = []
            selectedWindowID = nil
            errorText = nil
            failureNotice = nil
            commandResult = nil
            logsProtocol = false
            forceExit = nil
            isPresented = false
        }

        func finishControl() {
            guard isPresented else { return }
            let failure = startupDiagnostic
                ?? (attached ? nil : errorText ?? String(localized: "tmux exited before attaching to a session."))
            end()
            failureNotice = failure
        }

        func dismissFailureNotice() {
            failureNotice = nil
        }

        private func recordStartupDiagnostic(_ text: String) {
            let readable = String(String.UnicodeScalarView(text.unicodeScalars.prefix(512).filter {
                $0 == "\n" || !CharacterSet.controlCharacters.contains($0)
            })).trimmingCharacters(in: .whitespacesAndNewlines)
            if !readable.isEmpty { startupDiagnostic = readable }
        }

        func consume(_ data: Data) {
            guard !closing, let parser else { return }
            if logsProtocol {
                AppLog.info(.tmux, "[\(logID)] received \(data.count) control bytes")
            }
            if !parser.consume(data, emit: handle) {
                diagnose("control parser rejected a reply", warning: true)
                // Leave a broken reply stream by the tmux client's empty-line
                // handshake. It cannot be used to attribute another command.
                errorText = String(localized: "The tmux control reply was too large.")
                startupDiagnostic = errorText
                detach()
            }
            pump()
        }

        func setViewport(_ grid: Grid, customConfiguration: String, fontSize: Float?) {
            self.grid = Grid(columns: min(10_000, max(2, grid.columns)), rows: min(10_000, max(2, grid.rows)))
            self.customConfiguration = customConfiguration
            if self.fontSize != fontSize {
                self.fontSize = fontSize
                if let fontSize {
                    for pane in paneSessions.values where pane.terminal.fontSize != fontSize {
                        _ = pane.terminal.performBindingAction("set_font_size:\(fontSize)")
                    }
                }
            }
            pump()
        }

        func selectWindow(_ id: UInt64) {
            guard !closing, windows.contains(where: { $0.id == id }) else { return }
            showWindow(id)
            pending.removeAll { request in
                guard case .select = request else { return false }
                return true
            }
            pending.append(.select(id))
            pump()
        }

        func detach() {
            guard !closing else { return }
            closing = true
            // An empty control command tells tmux to detach. It also exits
            // clients waiting for the final newline after %exit.
            send?(Data([0x0a]))
        }

        func forceQuit() {
            // Send an empty command even after a graceful detach has stalled.
            send?(Data([0x0a]))
            let exit = forceExit
            end()
            exit?()
        }

        func newWindow() {
            enqueue("new-window")
        }

        func closeWindow(_ id: UInt64) {
            guard windows.contains(where: { $0.id == id }) else { return }
            enqueue("kill-window -t @\(id)")
        }

        func splitPane(in window: UInt64, sideBySide: Bool) {
            guard let pane = activePane(in: window) else { return }
            splitPane(pane, sideBySide: sideBySide)
        }

        func splitPane(_ pane: UInt64, sideBySide: Bool) {
            enqueue("split-window \(sideBySide ? "-h" : "-v") -t %\(pane)")
        }

        func closePane(in window: UInt64) {
            guard let pane = activePane(in: window) else { return }
            closePane(pane)
        }

        func closePane(_ pane: UInt64) {
            enqueue("kill-pane -t %\(pane)")
        }

        private func activePane(in window: UInt64) -> UInt64? {
            if window == selectedWindowID, let focusedPane { return focusedPane }
            return windows.first(where: { $0.id == window })?.panes.first(where: \.isActive)?.id
        }

        func runCommand(_ command: String) {
            let line = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.contains(where: \.isNewline), !line.utf8.contains(0) else { return }
            commandResult = nil
            enqueue(line, report: true)
        }

        private func enqueue(_ command: String, report: Bool = false) {
            guard attached, !closing else { return }
            pending.append(.command(command, report: report))
            pump()
        }

        var focusedSession: TmuxPaneSession? {
            if let focusedPane, let session = paneSessions[focusedPane] {
                return session
            }
            return selectedWindow?.panes.first(where: \.isActive).flatMap { paneSessions[$0.id] }
        }

        var focusedTerminal: TerminalViewState? { focusedSession?.terminal }

        var canCyclePanes: Bool {
            !closing && (selectedWindow?.panes.count ?? 0) > 1
        }

        func cyclePane(offset: Int) -> TerminalViewState? {
            guard canCyclePanes, let window = selectedWindow,
                  let current = window.panes.firstIndex(where: { $0.id == activePane(in: window.id) })
            else { return nil }
            let next = (current + offset + window.panes.count) % window.panes.count
            let id = window.panes[next].id
            guard let terminal = paneSessions[id]?.terminal else { return nil }
            focusPane(id)
            if terminal.attachedPlatformView?.acquireProgrammaticFocus() != true {
                terminal.requestFocus()
            }
            return terminal
        }

        func focusPane(_ pane: UInt64) {
            guard !closing, paneSessions[pane] != nil, pane != focusedPane else { return }
            let previous = focusedPane ?? selectedWindow?.panes.first(where: \.isActive)?.id
            focusedPane = pane
            // A second shortcut can arrive before tmux acknowledges the first.
            // Compare with local focus so a quick round trip still selects the last pane.
            if previous != pane {
                pending.append(.focus(pane))
                pump()
            }
        }

        func pane(_ id: UInt64) -> TmuxPaneSession? {
            paneSessions[id]
        }

        func mountPane(_ id: UInt64, token: UUID, metrics: TerminalGridMetrics) {
            let grid = Grid(columns: Int(metrics.columns), rows: Int(metrics.rows))
            let mount = Mount(token: token, grid: grid)
            guard !closing, paneSessions[id] != nil, mounts[id] != mount else { return }
            mounts[id] = mount
            livePanes.remove(id)
            diagnose("pane %\(id) Ghostty grid \(grid), surface \(metrics.widthPixels)x\(metrics.heightPixels) px, cell \(metrics.cellWidthPixels)x\(metrics.cellHeightPixels) px")
            pump()
        }

        func unmountPane(_ id: UInt64, token: UUID) {
            guard mounts[id]?.token == token else { return }
            mounts.removeValue(forKey: id)
            livePanes.remove(id)
            captureWait.removeValue(forKey: id)
            diagnose("pane %\(id) unmounted")
            if let pane = paneSessions[id] {
                pause?.update(pane: pane.backpressureID, paused: false)
            }
        }

        private func paneDidResize(_ id: UInt64, from session: UUID, to grid: Grid) {
            guard !closing, let pane = paneSessions[id], pane.backpressureID == session,
                  pane.engineGrid != grid else { return }
            pane.engineGrid = grid
            livePanes.remove(id)
            diagnose("pane %\(id) Ghostty backend resize \(grid)")
            pump()
        }

        func updateAppearance() {
            let theme = GhosttyAppConfiguration.theme(custom: paneConfiguration)
            for pane in paneSessions.values {
                pane.terminal.controller.setTheme(theme)
            }
        }

        func updateKeyboardBar() {
            for pane in paneSessions.values {
                KeyboardBarStore.shared.apply(to: pane.terminal)
            }
        }

        func lockAttributes(for window: UInt64) -> TabAttributes {
            if let attributes = windowLocks[window] { return attributes }
            let attributes = TabAttributes()
            windowLocks[window] = attributes
            return attributes
        }

        func resignPaneFocus() {
            for pane in paneSessions.values { pane.setVisibility(false) }
        }

        private var paneConfiguration: String {
            customConfiguration + "\nwindow-padding-x = 0\nwindow-padding-y = 0"
        }

        private func showWindow(_ id: UInt64?) {
            guard id != selectedWindowID || paneSessions.isEmpty else { return }
            resignPaneFocus()
            mounts.removeAll()
            livePanes.removeAll()
            presentedPanes.removeAll()
            focusedPane = nil
            pause?.reset()
            selectedWindowID = id
            paneSessions.removeAll()
            selectedLockObservation = id.map { id in
                lockAttributes(for: id).$lock.removeDuplicates().sink { [weak self] lock in
                    guard let self else { return }
                    for pane in paneSessions.values { pane.setTabLock(lock) }
                }
            }
            syncPanes()
        }

        private func syncPanes() {
            let visible = selectedWindow?.panes ?? []
            let ids = Set(visible.map(\.id))
            if let focusedPane, !ids.contains(focusedPane) { self.focusedPane = nil }
            for id in Array(paneSessions.keys) where !ids.contains(id) {
                if let session = paneSessions.removeValue(forKey: id) {
                    session.setVisibility(false)
                    pause?.remove(pane: session.backpressureID)
                }
                mounts.removeValue(forKey: id)
                livePanes.remove(id)
                presentedPanes.remove(id)
            }
            for geometry in visible where paneSessions[geometry.id] == nil {
                let id = geometry.id
                let backpressureID = UUID()
                pause?.register(pane: backpressureID)
                paneSessions[id] = TmuxPaneSession(
                    backpressureID: backpressureID,
                    configuration: paneConfiguration,
                    fontSize: fontSize,
                    tabLock: selectedWindowID.flatMap { windowLocks[$0]?.lock },
                    onLockedTouch: { [weak self] in self?.onLockedTouch?() },
                    write: { [weak self] bytes in
                        Task { @MainActor [weak self] in self?.write(bytes, to: id, from: backpressureID) }
                    },
                    resize: { [weak self] viewport in
                        let grid = Grid(columns: Int(viewport.columns), rows: Int(viewport.rows))
                        DispatchQueue.main.async { [weak self] in
                            self?.paneDidResize(id, from: backpressureID, to: grid)
                        }
                    },
                    backlog: { [pause] value in pause?.update(pane: backpressureID, paused: value) },
                )
            }
        }

        private func write(_ data: Data, to pane: UInt64, from session: UUID) {
            // Capture gates incoming updates for a new surface. Input still
            // belongs to the pane while a capture is queued or in flight.
            guard !closing, paneSessions[pane]?.backpressureID == session, !data.isEmpty else { return }
            guard data.count <= 512 * 1024 - pendingInputBytes else {
                errorText = String(localized: "The tmux input queue is full.")
                return
            }
            focusPane(pane)
            for offset in stride(from: 0, to: data.count, by: 512) {
                let start = data.startIndex + offset
                let end = min(start + 512, data.endIndex)
                pending.append(.input(pane, Data(data[start..<end])))
            }
            pendingInputBytes += data.count
            pump()
        }

        private func invalidateScreens() {
            captureGeneration &+= 1
            livePanes.removeAll()
        }

        private func nextCapture() -> Capture? {
            for pane in selectedWindow?.panes ?? [] where !livePanes.contains(pane.id) {
                let engineGrid = paneSessions[pane.id]?.engineGrid
                if let mount = mounts[pane.id], pane.grid.canReplay(view: mount.grid, engine: engineGrid) {
                    captureWait.removeValue(forKey: pane.id)
                    return Capture(pane: pane.id, mount: mount, generation: captureGeneration)
                }
                let actual = mounts[pane.id]?.grid.description ?? "unavailable"
                let engine = engineGrid?.description ?? "unavailable"
                let reason = "pane %\(pane.id) awaiting capture: tmux \(pane.grid), Ghostty view \(actual), backend \(engine)"
                if captureWait[pane.id] != reason {
                    captureWait[pane.id] = reason
                    diagnose(reason)
                }
            }
            return nil
        }

        private func diagnose(_ message: String, warning: Bool = false) {
            let message = "[\(logID)] \(message)"
            if warning {
                AppLog.warning(.tmux, message)
            } else {
                AppLog.info(.tmux, message)
            }
        }

        private func handle(_ event: TmuxControlParser.Event) {
            switch event {
            case let .output(pane, bytes):
                guard let paneSession = paneSessions[pane] else { return }
                let output = paneSession.output.consume(bytes)
                if livePanes.contains(pane) {
                    if !output.isEmpty, loggedLiveOutput.insert(pane).inserted {
                        diagnose("pane %\(pane) forwarded first live output to Ghostty (\(output.count) bytes)")
                    }
                    paneSession.session.receive(output)
                } else if loggedEarlyOutput.insert(pane).inserted {
                    diagnose("pane %\(pane) received output before capture (\(bytes.count) bytes)")
                }
            case let .reply(isCommand, failed, body):
                if !attached, !isCommand, failed { recordStartupDiagnostic(body) }
                guard isCommand, let request = inFlight else { return }
                inFlight = nil
                finish(request, failed: failed, output: body)
            case .attached:
                startupDiagnostic = nil
                diagnose("received %session-changed; \(grid == nil ? "awaiting viewport" : "viewport available")")
                attached = true
                needsLayout = true
            case let .windowsChanged(window):
                if let window, window == selectedWindowID { invalidateScreens() }
                needsLayout = true
            case let .diagnostic(text):
                if !attached, startupDiagnostic == nil { recordStartupDiagnostic(text) }
            case let .exited(reason):
                if !closing, startupDiagnostic == nil, reason != "detached" { recordStartupDiagnostic(reason) }
                diagnose("received %exit")
                // tmux -CC may wait for an empty line before writing ST.
                if !closing { send?(Data([0x0a])) }
                closing = true
            case let .paused(pane):
                livePanes.remove(pane)
                pending.append(.resume(pane))
            }
        }

        private func finish(_ command: Request, failed: Bool, output: String) {
            switch command {
            case let .resize(grid):
                diagnose("tmux resize \(grid) \(failed ? "failed" : "acknowledged")", warning: failed)
                if failed { errorText = String(localized: "tmux refused the terminal size.") }
                needsLayout = true
            case .layout:
                guard sentGrid == grid else { return }
                if failed {
                    diagnose("list-panes failed", warning: true)
                    errorText = String(localized: "Could not read the tmux windows.")
                    return
                }
                let layout = Self.parseLayout(output)
                diagnose("list-panes returned \(layout.count) windows and \(layout.reduce(0) { $0 + $1.panes.count }) panes")
                windows = layout
                // A selection requested locally can still be in the queue.
                let hasQueuedSelection = pending.contains { if case .select = $0 { true } else { false } }
                let selection = hasQueuedSelection && layout.contains(where: { $0.id == selectedWindowID })
                    ? selectedWindowID : (layout.first(where: \.isActive) ?? layout.first)?.id
                showWindow(selection)
                syncPanes()
                let windowIDs = Set(layout.map(\.id))
                windowLocks = windowLocks.filter { windowIDs.contains($0.key) }
            case let .capturePosition(capture):
                // Both commands were submitted together. Keep waiting for
                // the screen's guard even if the cursor query failed.
                let snapshot = failed ? nil : TmuxPaneSnapshot(output)
                if snapshot == nil { diagnose("pane %\(capture.pane) screen metadata unavailable", warning: true) }
                inFlight = .captureScreen(capture, snapshot)
            case let .captureScreen(capture, snapshot):
                let id = capture.pane
                guard sentGrid == grid, capture.generation == captureGeneration, mounts[id] == capture.mount,
                      let pane = paneSessions[id], pane.engineGrid == capture.mount.grid else {
                    diagnose("pane %\(id) discarded capture after a layout or mount change")
                    return
                }
                guard !failed, let snapshot else {
                    diagnose("pane %\(id) capture unavailable; enabling live output", warning: true)
                    finishPaneCapture(id)
                    return
                }
                let snapshotGrid = Grid(columns: snapshot.columns, rows: snapshot.rows)
                guard capture.mount.grid == snapshotGrid else {
                    diagnose("pane %\(id) discarded capture: tmux grid \(snapshotGrid), Ghostty grid \(capture.mount.grid)", warning: true)
                    livePanes.remove(id)
                    needsLayout = true
                    return
                }
                let screen = snapshot.render(output)
                pane.session.receiveReplay(screen)
                diagnose("pane %\(id) queued capture for Ghostty at \(snapshotGrid), alternate=\(snapshot.isAlternateScreen) (\(screen.count) bytes)")
                finishPaneCapture(id)
            case .input where failed:
                diagnose("tmux send-keys failed", warning: true)
                errorText = String(localized: "tmux refused input for this pane.")
            case let .command(_, report):
                if report {
                    commandResult = if !output.isEmpty {
                        output
                    } else if failed {
                        String(localized: "tmux command failed.")
                    } else {
                        String(localized: "tmux command completed.")
                    }
                } else if failed {
                    errorText = output.isEmpty ? String(localized: "tmux command failed.") : output
                }
                needsLayout = true
            case .select, .focus:
                needsLayout = true
            case .input, .resume:
                break
            }
        }

        private func finishPaneCapture(_ id: UInt64) {
            livePanes.insert(id)
            if !presentedPanes.contains(id) { presentedPanes.insert(id) }
        }

        private func pump() {
            guard attached, !closing, inFlight == nil, let grid, let send else { return }
            let request: Request
            let command: String
            if sentGrid != grid {
                sentGrid = grid
                invalidateScreens()
                request = .resize(grid)
                diagnose("sending resize \(grid)")
                command = "refresh-client -C \(grid.columns)x\(grid.rows)"
            } else if case let .select(id)? = pending.first {
                // A tap should start the selection before secondary layout
                // or screenshot work, once earlier user commands are sent.
                request = pending.removeFirst()
                command = "select-window -t @\(id)"
            } else if needsLayout {
                needsLayout = false
                request = .layout
                command = "list-panes -s -F '#{window_id} #{window_width} #{window_height} #{window_active} #{window_zoomed_flag} #{pane_id} #{pane_left} #{pane_top} #{pane_width} #{pane_height} #{pane_active} #{window_name}'"
            } else if let capture = nextCapture() {
                request = .capturePosition(capture)
                diagnose("requesting pane %\(capture.pane) capture at \(capture.mount.grid)")
                command = "display-message -p -t %\(capture.pane) '\(TmuxPaneSnapshot.format)'"
                    + "\ncapture-pane -p -e -t %\(capture.pane)"
            } else {
                guard !pending.isEmpty else { return }
                request = pending.removeFirst()
                switch request {
                case let .focus(id):
                    command = "select-pane -t %\(id)"
                case let .input(id, bytes):
                    pendingInputBytes -= bytes.count
                    let hex = bytes.map { String($0, radix: 16) }.joined(separator: " ")
                    command = "send-keys -H -t %\(id) \(hex)"
                case let .resume(id):
                    command = "refresh-client -A '%\(id):continue'"
                case let .command(line, _):
                    command = line
                case .layout, .resize, .capturePosition, .captureScreen, .select:
                    return
                }
            }
            inFlight = request
            if logsProtocol, let operation = command.split(separator: " ").first {
                diagnose("sent \(operation)")
            }
            send(Data((command + "\n").utf8))
        }

        static func parseLayout(_ output: String) -> [Window] {
            var order: [UInt64] = []
            var metadata: [UInt64: (title: String, grid: Grid, active: Bool)] = [:]
            var panes: [UInt64: [PaneGeometry]] = [:]
            for line in output.split(separator: "\n") {
                let fields = line.split(separator: " ", maxSplits: 11, omittingEmptySubsequences: false)
                guard fields.count == 12,
                      fields[0].first == "@", let window = UInt64(fields[0].dropFirst()),
                      fields[5].first == "%", let pane = UInt64(fields[5].dropFirst())
                else { continue }
                let numbers = [1, 2, 6, 7, 8, 9].compactMap { Int(fields[$0]) }
                guard numbers.count == 6, numbers.allSatisfy({ (0...10_000).contains($0) }),
                      numbers[0] > 0, numbers[1] > 0, numbers[4] > 0, numbers[5] > 0
                else { continue }
                let zoomed = fields[4] == "1"
                let active = fields[10] == "1"
                if metadata[window] == nil {
                    order.append(window)
                    metadata[window] = (String(fields[11]), Grid(columns: numbers[0], rows: numbers[1]), fields[3] == "1")
                }
                if !zoomed || active {
                    panes[window, default: []].append(PaneGeometry(
                        id: pane,
                        x: zoomed ? 0 : numbers[2],
                        y: zoomed ? 0 : numbers[3],
                        columns: zoomed ? numbers[0] : numbers[4],
                        rows: zoomed ? numbers[1] : numbers[5],
                        isActive: active,
                    ))
                }
            }
            return order.compactMap { id in
                guard let info = metadata[id], let panes = panes[id] else { return nil }
                return Window(id: id, title: info.title, grid: info.grid, isActive: info.active, panes: panes)
            }
        }
    }

    @MainActor
    final class TmuxPaneSession {
        let backpressureID: UUID
        let terminal: TerminalViewState
        let session: InMemoryTerminalSession
        var engineGrid: TmuxPaneGrid?
        var output = TmuxPaneOutput()
        private var tabLock: TabLock?

        init(
            backpressureID: UUID,
            configuration: String,
            fontSize: Float?,
            tabLock: TabLock?,
            onLockedTouch: @escaping () -> Void,
            write: @escaping @Sendable (Data) -> Void,
            resize: @escaping @Sendable (InMemoryTerminalViewport) -> Void,
            backlog: @escaping @Sendable (Bool) -> Void,
        ) {
            self.backpressureID = backpressureID
            self.tabLock = tabLock
            // The view publishes its requested size before Ghostty's IO
            // thread applies it. The backend callback runs under the same
            // lock as replay, so a snapshot cannot paint into the old grid.
            session = InMemoryTerminalSession(write: write, resize: resize, suppressesPixelOnlyResizes: true)
            session.setOutputBacklogHandler(highWater: 512 * 1024, lowWater: 256 * 1024, backlog)
            let theme = GhosttyAppConfiguration.theme(custom: configuration)
            terminal = TerminalViewState(theme: theme, terminalConfiguration: GhosttyAppConfiguration.terminal)
            terminal.configuration = TerminalSurfaceOptions(
                backend: .inMemory(session),
                fontSize: fontSize,
                scrollBehavior: SmoothScrolling.behavior,
            )
            terminal.onOpenURL = { link, _ in TerminalLinkOpener.open(link) }
            terminal.makePlatformView = { [weak self] in
                let view = LockableTerminalView(frame: .zero)
                view.applyTabLock(self?.tabLock)
                view.onLockedTouch = onLockedTouch
                view.permitsTerminalFocus = { [weak self] in
                    self?.terminal.isSurfaceVisible == true
                }
                return view
            }
            KeyboardBarStore.shared.apply(to: terminal)
        }

        func setTabLock(_ lock: TabLock?) {
            tabLock = lock
            (terminal.attachedPlatformView as? LockableTerminalView)?.applyTabLock(lock)
        }

        func setVisibility(_ visible: Bool) {
            if terminal.isSurfaceVisible != visible { terminal.isSurfaceVisible = visible }
            if !visible, let view = terminal.attachedPlatformView, view.isFirstResponder {
                view.resignFirstResponder()
            }
        }
    }

    final class TmuxPaneBackpressure: @unchecked Sendable {
        private let lock = NSLock()
        private var registered: Set<UUID> = []
        private var pausedPanes: Set<UUID> = []
        private let apply: @Sendable (Bool) -> Void

        init(apply: @escaping @Sendable (Bool) -> Void) {
            self.apply = apply
        }

        func register(pane: UUID) {
            lock.withLock { _ = registered.insert(pane) }
        }

        func remove(pane: UUID) {
            lock.withLock {
                registered.remove(pane)
                if pausedPanes.remove(pane) != nil, pausedPanes.isEmpty {
                    apply(false)
                }
            }
        }

        func update(pane: UUID, paused: Bool) {
            lock.withLock {
                guard registered.contains(pane) else { return }
                let wasEmpty = pausedPanes.isEmpty
                if paused {
                    pausedPanes.insert(pane)
                } else {
                    pausedPanes.remove(pane)
                }
                if wasEmpty != pausedPanes.isEmpty {
                    apply(!pausedPanes.isEmpty)
                }
            }
        }

        func reset() {
            lock.withLock {
                registered.removeAll()
                if !pausedPanes.isEmpty {
                    pausedPanes.removeAll()
                    apply(false)
                }
            }
        }
    }
#endif
