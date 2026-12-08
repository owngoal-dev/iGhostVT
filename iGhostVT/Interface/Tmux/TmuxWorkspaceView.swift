#if canImport(TmuxControl)
    import GhosttyTerminal
    import SwiftUI

    struct TmuxWorkspaceView: View {
        @ObservedObject var workspace: TmuxWorkspace
        @ObservedObject var hostTerminal: TerminalViewState
        let customConfiguration: String
        let isActive: Bool
        let isLocked: Bool
        @Environment(\.displayScale) private var displayScale
        @Environment(\.colorScheme) private var colorScheme
        @ObservedObject private var theme = AppTheme.shared

        var body: some View {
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
                        if let cell, let window = workspace.selectedWindow {
                            splitWindow(window, cell: cell)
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

        private func cellSize(for metrics: TerminalGridMetrics?) -> CGSize? {
            guard let metrics,
                  metrics.cellWidthPixels > 0, metrics.cellHeightPixels > 0,
                  displayScale > 0
            else { return nil }
            return CGSize(
                width: CGFloat(metrics.cellWidthPixels) / displayScale,
                height: CGFloat(metrics.cellHeightPixels) / displayScale,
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

        // Ghostty floors the view's point dimensions after pixel scaling.
        // Leave room for a floating-point round-off at integer pixel edges.
        private var pixelFraction: CGFloat { 0.25 / displayScale }

        private func splitWindow(_ window: TmuxWorkspace.Window, cell: CGSize) -> some View {
            ZStack(alignment: .topLeading) {
                Color.primary.opacity(0.16)
                ForEach(window.panes) { pane in
                    if let session = workspace.pane(pane.id) {
                        TmuxPaneView(
                            id: pane.id,
                            terminal: session.terminal,
                            workspace: workspace,
                            isActive: isActive,
                            isLocked: isLocked,
                        )
                        .id(ObjectIdentifier(session))
                        .frame(
                            width: CGFloat(pane.columns) * cell.width + pixelFraction,
                            height: CGFloat(pane.rows) * cell.height + pixelFraction,
                        )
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
        let id: UInt64
        @ObservedObject var terminal: TerminalViewState
        let workspace: TmuxWorkspace
        let isActive: Bool
        let isLocked: Bool
        @State private var mount = UUID()

        var body: some View {
            TerminalSurfaceView(context: terminal)
                .allowsHitTesting(isActive && !isLocked)
                .onReceive(terminal.$surfaceSize) { metrics in
                    if let metrics, terminal.attachedPlatformView != nil {
                        workspace.mountPane(
                            id, token: mount, grid: .init(columns: Int(metrics.columns), rows: Int(metrics.rows)),
                        )
                    }
                }
                .onReceive(terminal.$isFocused) { focused in
                    if focused { workspace.focusPane(id) }
                }
                .onAppear { updateVisibility() }
                .onChange(of: isActive) { _ in updateVisibility() }
                .onChange(of: isLocked) { _ in updateVisibility() }
                .onDisappear { workspace.unmountPane(id, token: mount) }
        }

        private func updateVisibility() {
            terminal.isSurfaceVisible = isActive
            if !isActive || isLocked {
                terminal.attachedPlatformView?.resignFirstResponder()
            }
        }
    }
#endif
