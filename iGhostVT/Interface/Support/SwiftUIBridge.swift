//
//  SwiftUIBridge.swift
//  iGhostVT
//

import SwiftUI

/// What only the SwiftUI interface needs from shared code. Goes away with it.
@MainActor
enum SwiftUIBridge {
    /// Before the first window exists.
    static func install() {
        TabManager.animate = { motion, change in
            withAnimation(motion == .smooth ? DS.Motion.smooth : DS.Motion.structure, change)
        }
        TabManager.willRemoveLastTabs = { tabs in
            for tab in tabs where tab.hasTerminalFocus {
                _ = tab.terminalView?.resignFirstResponder()
            }
        }
    }
}

extension AppTheme {
    func background(for scheme: ColorScheme) -> Color {
        Color(uiColor: backgroundColor.resolved(for: scheme))
    }

    func foreground(for scheme: ColorScheme) -> Color {
        Color(uiColor: foregroundColor.resolved(for: scheme))
    }

    func hairline(for scheme: ColorScheme) -> Color {
        Color(uiColor: hairlineColor.resolved(for: scheme))
    }
}

private extension UIColor {
    func resolved(for scheme: ColorScheme) -> UIColor {
        resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))
    }
}

extension Color {
    init(hex: String) {
        self.init(uiColor: UIColor(hex: hex))
    }
}

/// The accent every view under a hosting controller's root reads (`Color.accentColor` included).
private struct InterfaceAccentModifier: ViewModifier {
    @ObservedObject private var theme = AppTheme.shared
    @AppStorage(GhosttyAppConfiguration.customConfigurationKey) private var customConfiguration = ""

    func body(content: Content) -> some View {
        let color = Color(uiColor: InterfaceAccent.color)
        content
            .accentColor(color)
            .tint(color)
            .onAppear(perform: InterfaceAccent.applyToWindows)
    }
}

extension View {
    /// Goes at the root of every hosting controller, beside `interfaceTextSize()`.
    func interfaceAccent() -> some View {
        modifier(InterfaceAccentModifier())
    }

    /// The light / dark preference for a window that has just come up; goes beside `interfaceAccent()`.
    func interfaceAppearance() -> some View {
        onAppear(perform: AppearancePreference.applyToWindows)
    }

    /// Asks about the relay file opened last (`RelayImport.pending`), in
    /// this view's window.
    func relayImportPrompt() -> some View {
        modifier(WindowAlertPresenter(
            requests: RelayImport.pending,
            onFinish: { RelayImport.pending.send(nil) },
            makeAlert: { request, finish in RelayImport.alert(for: request, finish: finish) },
        ))
    }
}

extension KeyboardState {
    var isVisible: Bool {
        cover.isVisible
    }

    var overlap: CGFloat {
        cover.overlap
    }

    var isUndocked: Bool {
        cover.isUndocked
    }

    var showsAccessoryBarOnly: Bool {
        cover.showsBarOnly
    }
}

extension SessionKeepAlive {
    @MainActor
    static func toggleBinding(keepAlive: Binding<Bool>, heldByRemoteAccess: Bool) -> Binding<Bool> {
        Binding(
            get: { keepAlive.wrappedValue || heldByRemoteAccess },
            set: { keepAlive.wrappedValue = $0 },
        )
    }
}

#if !targetEnvironment(macCatalyst)
    struct NewTabMenuAnchor: UIViewRepresentable {
        let tabManager: TabManager
        let onOpen: () -> Void

        func makeUIView(context _: Context) -> UIButton {
            let button = UIButton(type: .custom)
            button.showsMenuAsPrimaryAction = true
            button.accessibilityLabel = String(localized: "New Tab")
            return button
        }

        func updateUIView(_ button: UIButton, context _: Context) {
            button.menu = UIMenu(children: [NewTabMenuElements.deferred(tabManager: tabManager, onOpen: onOpen)])
        }
    }
#endif
