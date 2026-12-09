#if canImport(TmuxControl)
    import SwiftUI
    import UIKit

    struct TmuxTabActions: View {
        let tab: TerminalTab
        let tabManager: TabManager
        let window: UIWindow?

        var body: some View {
            let workspace = tab.store.tmux
            if let id = tab.tmuxWindowID {
                Button { workspace.splitPane(in: id, sideBySide: true) } label: {
                    Label("Split Pane Side by Side", systemImage: "rectangle.split.2x1")
                }
                Button { workspace.splitPane(in: id, sideBySide: false) } label: {
                    Label("Split Pane Top and Bottom", systemImage: "rectangle.split.1x2")
                }
                Button(role: .destructive) { workspace.closePane(in: id) } label: {
                    Label("Close Pane", systemImage: "rectangle.badge.minus")
                }
            }
            Menu {
                Button(action: workspace.detach) {
                    Label("Detach Cleanly", systemImage: "eject")
                }
                Button(role: .destructive, action: workspace.forceQuit) {
                    Label("Force-Quit tmux Mode", systemImage: "xmark.circle")
                }
                Button { workspace.logsProtocol.toggle() } label: {
                    Label(workspace.logsProtocol ? "Turn Logging Off" : "Turn Logging On", systemImage: "doc.text")
                }
                Button { TmuxCommandPanel.open(workspace, in: window) } label: {
                    Label("Run tmux Command…", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .disabled(window == nil)
            } label: {
                Label("tmux Controls", systemImage: "terminal")
            }
            if tab.tmuxWindowID != nil {
                Divider()
                Button(role: .destructive) { tabManager.requestClose(tab, from: .contextMenu) } label: {
                    Label("Close Tab", systemImage: "trash")
                }
            }
        }
    }

    final class TmuxCommandPanel: OverlayPanelController {
        private let workspace: TmuxWorkspace

        private init(workspace: TmuxWorkspace) {
            self.workspace = workspace
            super.init()
            modalPresentationStyle = .formSheet
        }

        override var wantsPresentation: Bool { workspace.isPresented }

        static func open(_ workspace: TmuxWorkspace, in window: UIWindow?) {
            // Let the context menu release its presentation before opening the form.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak workspace, weak window] in
                guard let workspace else { return }
                TmuxCommandPanel(workspace: workspace).present(in: window)
            }
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .systemBackground
            install(TmuxCommandForm(workspace: workspace) { [weak self] in self?.dismiss(animated: true) })
        }
    }

    private struct TmuxCommandForm: View {
        @ObservedObject var workspace: TmuxWorkspace
        let dismiss: () -> Void
        @State private var command = ""
        @FocusState private var commandFocused: Bool

        var body: some View {
            NavigationView {
                Form {
                    TextField("tmux command", text: $command)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($commandFocused)
                        .submitLabel(.go)
                        .onSubmit(runCommand)
                    if let result = workspace.commandResult {
                        Text(verbatim: result)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                .navigationTitle("Run tmux Command")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done", action: dismiss) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Run", action: runCommand).disabled(command.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .navigationViewStyle(.stack)
            .onAppear { commandFocused = true }
            .onChange(of: workspace.isPresented) { if !$0 { dismiss() } }
        }

        private func runCommand() {
            workspace.runCommand(command)
        }
    }
#endif
