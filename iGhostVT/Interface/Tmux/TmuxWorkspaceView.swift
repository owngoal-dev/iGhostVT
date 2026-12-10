#if canImport(TmuxControl)
    import GhosttyTerminal
    import SwiftUI

    struct TmuxWorkspaceView: View {
        @ObservedObject var workspace: TmuxWorkspace
        @ObservedObject var hostTerminal: TerminalViewState
        let customConfiguration: String
        let isActive: Bool
        @Environment(\.colorScheme) private var colorScheme
        @ObservedObject private var theme = AppTheme.shared

        var body: some View {
            let scale = surfaceScale
            let cell = cellSize(for: hostTerminal.surfaceSize)
            VStack(spacing: 0) {
                if let error = workspace.errorText {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                }
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        theme.background(for: colorScheme)
                        if let scale, let cell, let window = workspace.selectedWindow {
                            splitWindow(window, cell: cell, scale: scale)
                        } else if workspace.errorText == nil {
                            ProgressView("Opening tmux windows…")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .clipped()
                    .onReceive(hostTerminal.$surfaceSize) { metrics in
                        updateViewport(proxy.size, cell: cellSize(for: metrics))
                    }
                    .onChange(of: proxy.size) { size in updateViewport(size, cell: cell) }
                    .onChange(of: hostTerminal.fontSize) { _ in updateViewport(proxy.size, cell: cell) }
                    .onChange(of: workspace.isPresented) { _ in updateViewport(proxy.size, cell: cell) }
                    .onChange(of: isActive) { _ in updateViewport(proxy.size, cell: cell) }
                }
            }
            .background(theme.background(for: colorScheme))
            .onChange(of: theme.selection) { _ in workspace.updateAppearance() }
            .onReceive(KeyboardBarStore.shared.$entries) { _ in workspace.updateKeyboardBar() }
        }

        // Ghostty sizes the UIKit surface in native display pixels. SwiftUI's
        // display scale can differ, for example when display zoom is enabled.
        private var surfaceScale: CGFloat? {
            hostTerminal.attachedPlatformView?.contentScaleFactor
        }

        private func cellSize(for metrics: TerminalGridMetrics?) -> CGSize? {
            guard let metrics,
                  metrics.cellWidthPixels > 0, metrics.cellHeightPixels > 0,
                  let scale = surfaceScale, scale > 0
            else { return nil }
            return CGSize(
                width: CGFloat(metrics.cellWidthPixels) / scale,
                height: CGFloat(metrics.cellHeightPixels) / scale,
            )
        }

        private func updateViewport(_ size: CGSize, cell: CGSize?) {
            guard isActive, workspace.isPresented, let cell else { return }
            let columns = Int(size.width / cell.width)
            let rows = Int(size.height / cell.height)
            guard columns >= 2, rows >= 2 else { return }
            workspace.setViewport(
                .init(columns: columns, rows: rows),
                customConfiguration: customConfiguration,
                fontSize: hostTerminal.fontSize,
            )
        }

        private func splitWindow(_ window: TmuxWorkspace.Window, cell: CGSize, scale: CGFloat) -> some View {
            // SwiftUI can round the hosted view's frame before Ghostty floors
            // its pixel dimensions. Give the surface room to keep its last row
            // and column, then clip the excess to the pane's layout rectangle.
            let allowance = min(2 / scale, min(cell.width, cell.height) / 2)
            return ZStack(alignment: .topLeading) {
                Color.primary.opacity(0.16)
                ForEach(window.panes) { pane in
                    if let session = workspace.pane(pane.id) {
                        let width = CGFloat(pane.columns) * cell.width
                        let height = CGFloat(pane.rows) * cell.height
                        TmuxPaneView(
                            pane: pane,
                            session: session,
                            workspace: workspace,
                            isActive: isActive,
                            hasScreen: workspace.presentedPanes.contains(pane.id),
                        )
                        .id(ObjectIdentifier(session))
                        .frame(width: width + allowance, height: height + allowance)
                        .frame(width: width, height: height, alignment: .topLeading)
                        .clipped()
                        .offset(x: CGFloat(pane.x) * cell.width, y: CGFloat(pane.y) * cell.height)
                    }
                }
            }
            .frame(width: CGFloat(window.grid.columns) * cell.width, height: CGFloat(window.grid.rows) * cell.height)
            .clipped()
        }
    }

    private struct TmuxPaneView: View {
        let pane: TmuxWorkspace.PaneGeometry
        let session: TmuxPaneSession
        @ObservedObject var terminal: TerminalViewState
        let workspace: TmuxWorkspace
        let isActive: Bool
        let hasScreen: Bool
        @State private var mount = UUID()
        @State private var showsWait = false

        init(pane: TmuxWorkspace.PaneGeometry, session: TmuxPaneSession, workspace: TmuxWorkspace, isActive: Bool, hasScreen: Bool) {
            self.pane = pane
            self.session = session
            terminal = session.terminal
            self.workspace = workspace
            self.isActive = isActive
            self.hasScreen = hasScreen
        }

        private var hasExpectedSize: Bool {
            guard let metrics = terminal.surfaceSize else { return false }
            return Int(metrics.columns) == pane.columns && Int(metrics.rows) == pane.rows
        }

        private var isWaiting: Bool { !hasExpectedSize || !hasScreen }

        var body: some View {
            TerminalSurfaceView(context: terminal)
                .allowsHitTesting(isActive)
                .onReceive(terminal.$surfaceSize) { metrics in
                    if let metrics, terminal.attachedPlatformView != nil {
                        workspace.mountPane(pane.id, token: mount, metrics: metrics)
                    }
                }
                .onReceive(terminal.$isFocused) { focused in
                    if focused { workspace.focusPane(pane.id) }
                }
                .overlay {
                    if isActive, showsWait, isWaiting {
                        if hasExpectedSize {
                            ProgressView("Opening tmux windows…")
                                .allowsHitTesting(false)
                        } else {
                            ProgressView("Waiting for tmux pane size…")
                                .allowsHitTesting(false)
                        }
                    }
                }
                .task(id: isWaiting) {
                    showsWait = false
                    guard isWaiting else { return }
                    // Avoid flashing a status during a normal resize.
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if !Task.isCancelled { showsWait = true }
                }
                .onAppear { session.setVisibility(isActive) }
                .onChange(of: isActive) { session.setVisibility($0) }
                .onDisappear {
                    session.setVisibility(false)
                    workspace.unmountPane(pane.id, token: mount)
                }
        }
    }
#endif
