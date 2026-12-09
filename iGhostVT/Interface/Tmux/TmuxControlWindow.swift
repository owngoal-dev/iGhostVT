import SwiftUI

#if canImport(TmuxControl)
    struct TmuxTabActions: View {
        let tab: TerminalTab
        let tabManager: TabManager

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
            Button { tabManager.showTmuxControls(workspace) } label: {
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

    @MainActor
    enum TmuxControlWindow {
        private static let activityType = "wiki.qaq.ighostvt.tmux-controls"
        private static var pending: [UUID: TmuxWorkspace] = [:]

        static func isRequested(in activities: Set<NSUserActivity>) -> Bool {
            activities.contains { $0.activityType == activityType }
        }

        static func takeWorkspace(from activities: Set<NSUserActivity>) -> TmuxWorkspace? {
            guard let activity = activities.first(where: { $0.activityType == activityType }),
                  let value = activity.targetContentIdentifier, let id = UUID(uuidString: value)
            else { return nil }
            return pending.removeValue(forKey: id)
        }

        static func open(_ workspace: TmuxWorkspace, fallback: @escaping @MainActor () -> Void) {
            guard UIApplication.shared.supportsMultipleScenes else {
                fallback()
                return
            }
            if let scene = UIApplication.shared.connectedScenes.first(where: {
                ($0.delegate as? TmuxControlSceneDelegate)?.workspace === workspace
            }) {
                UIApplication.shared.requestSceneSessionActivation(scene.session, userActivity: nil, options: nil) { _ in
                    DispatchQueue.main.async { fallback() }
                }
            } else if pending[workspace.id] == nil {
                let activity = NSUserActivity(activityType: activityType)
                activity.targetContentIdentifier = workspace.id.uuidString
                pending[workspace.id] = workspace
                UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: nil) { _ in
                    DispatchQueue.main.async {
                        pending.removeValue(forKey: workspace.id)
                        fallback()
                    }
                }
            }
        }
    }

    @objc(TmuxControlSceneDelegate)
    final class TmuxControlSceneDelegate: UIResponder, UIWindowSceneDelegate {
        var window: UIWindow?
        weak var workspace: TmuxWorkspace?

        func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
            guard let scene = scene as? UIWindowScene,
                  let workspace = TmuxControlWindow.takeWorkspace(from: options.userActivities), workspace.isPresented
            else {
                UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
                return
            }
            self.workspace = workspace
            scene.title = String(localized: "tmux Controls")
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: TmuxControlMenu(workspace: workspace) {
                UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
            })
            self.window = window
            window.makeKeyAndVisible()
        }
    }

    private struct TmuxControlMenu: View {
        @ObservedObject var workspace: TmuxWorkspace
        let dismiss: () -> Void
        @State private var command = ""
        @State private var isEditingCommand = false
        @FocusState private var commandFocused: Bool

        var body: some View {
            NavigationView {
                List {
                    if isEditingCommand {
                        Section {
                            TextField("tmux command", text: $command)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .focused($commandFocused)
                                .onAppear { commandFocused = true }
                                .onSubmit(runCommand)
                            Button("Run", action: runCommand)
                            Button("Cancel") { isEditingCommand = false }
                        }
                    } else {
                        Section("Command Menu") {
                            actionRow("Detach Cleanly", key: .escape, hint: "Esc", action: workspace.detach)
                            actionRow("Force-Quit tmux Mode", key: "x", hint: "X", role: .destructive, action: workspace.forceQuit)
                            actionRow(workspace.logsProtocol ? "Turn Logging Off" : "Turn Logging On", key: "l", hint: "L") {
                                workspace.logsProtocol.toggle()
                            }
                            actionRow("Run tmux Command…", key: "c", hint: "C") { isEditingCommand = true }
                        }
                    }
                    if let result = workspace.commandResult {
                        Text(verbatim: result).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    }
                }
                .navigationTitle("tmux Mode Started")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done", action: dismiss) } }
            }
            .navigationViewStyle(.stack)
            .onChange(of: workspace.isPresented) { if !$0 { dismiss() } }
        }

        private func actionRow(
            _ title: LocalizedStringKey, key: KeyEquivalent, hint: String,
            role: ButtonRole? = nil, action: @escaping () -> Void,
        ) -> some View {
            Button(role: role, action: action) {
                HStack {
                    Text(title)
                    Spacer()
                    Text(verbatim: hint).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
            .keyboardShortcut(key, modifiers: [])
        }

        private func runCommand() {
            workspace.runCommand(command)
            command = ""
            isEditingCommand = false
        }
    }
#endif

extension View {
    func tmuxControlSheet(_ manager: TabManager) -> some View {
        #if canImport(TmuxControl)
            sheet(item: Binding(get: { manager.tmuxControlSheet }, set: { manager.tmuxControlSheet = $0 })) { workspace in
                TmuxControlMenu(workspace: workspace) { manager.tmuxControlSheet = nil }
            }
        #else
            self
        #endif
    }
}
