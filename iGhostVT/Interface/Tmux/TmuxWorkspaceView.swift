#if canImport(TmuxControl)
    import GhosttyTerminal
    import SwiftUI

    struct TmuxWorkspaceView: View {
        @ObservedObject var workspace: TmuxWorkspace
        @ObservedObject var hostTerminal: TerminalViewState
        let customConfiguration: String
        let isActive: Bool
        let isLocked: Bool
        @Environment(\.colorScheme) private var colorScheme
        @ObservedObject private var theme = AppTheme.shared

        var body: some View {
            let scale = surfaceScale
            let cell = cellSize(for: hostTerminal.surfaceSize)
            VStack(spacing: 0) {
                windowPicker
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

        private var windowPicker: some View {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(workspace.windows) { window in
                            Button {
                                workspace.selectWindow(window.id)
                            } label: {
                                Text(window.title.isEmpty ? "@\(window.id)" : window.title)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        window.id == workspace.selectedWindowID ? Color.primary.opacity(0.12) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6),
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(window.id == workspace.selectedWindowID ? .isSelected : [])
                        }
                    }
                }
                Button(action: workspace.detach) {
                    Image(systemName: "eject")
                        .padding(8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Detach tmux")
            }
            .font(.subheadline)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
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
                            terminal: session.terminal,
                            workspace: workspace,
                            isActive: isActive,
                            isLocked: isLocked,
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
        @ObservedObject var terminal: TerminalViewState
        let workspace: TmuxWorkspace
        let isActive: Bool
        let isLocked: Bool
        @State private var mount = UUID()
        @State private var showsSizeWait = false

        private var hasExpectedSize: Bool {
            guard let metrics = terminal.surfaceSize else { return false }
            return Int(metrics.columns) == pane.columns && Int(metrics.rows) == pane.rows
        }

        var body: some View {
            TerminalSurfaceView(context: terminal)
                .allowsHitTesting(isActive && !isLocked)
                .onReceive(terminal.$surfaceSize) { metrics in
                    if let metrics, terminal.attachedPlatformView != nil {
                        workspace.mountPane(pane.id, token: mount, metrics: metrics)
                    }
                }
                .onReceive(terminal.$isFocused) { focused in
                    if focused { workspace.focusPane(pane.id) }
                }
                .overlay {
                    if isActive, showsSizeWait, !hasExpectedSize {
                        ProgressView("Waiting for tmux pane size…")
                            .allowsHitTesting(false)
                    }
                }
                .task(id: hasExpectedSize) {
                    showsSizeWait = false
                    guard !hasExpectedSize else { return }
                    // Avoid flashing a status during a normal resize.
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if !Task.isCancelled { showsSizeWait = true }
                }
                .onAppear { updateVisibility() }
                .onChange(of: isActive) { _ in updateVisibility() }
                .onChange(of: isLocked) { _ in updateVisibility() }
                .onDisappear { workspace.unmountPane(pane.id, token: mount) }
        }

        private func updateVisibility() {
            terminal.isSurfaceVisible = isActive
            if !isActive || isLocked {
                terminal.attachedPlatformView?.resignFirstResponder()
            }
        }
    }
#endif
