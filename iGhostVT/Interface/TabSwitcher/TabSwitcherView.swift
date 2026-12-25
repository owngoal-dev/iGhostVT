import SwiftUI
import UIKit

/// UIKit full-screen host for `TabSwitcherView` (avoids SwiftUI `fullScreenCover` stuck-bool bug).
final class TabSwitcherPanel: UIViewController {
    private let tabManager: TabManager
    private let onClose: () -> Void
    var onAppear: (() -> Void)?
    var onDisappear: (() -> Void)?

    init(tabManager: TabManager, onClose: @escaping () -> Void) {
        self.tabManager = tabManager
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .coverVertical
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let switcher = TabSwitcherView(tabManager: tabManager) { [weak self] in
            self?.onClose()
        }
        let host = UIHostingController(
            rootView: switcher.interfaceTextSize().interfaceAccent().interfaceAppearance()
        )
        host.view.backgroundColor = .clear
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onAppear?()
        // No card takes the keyboard, and Escape would reach nothing.
        becomeFirstResponder()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onDisappear?()
    }

    override var canBecomeFirstResponder: Bool {
        true
    }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close))]
    }

    @objc private func close() {
        onClose()
    }
}

struct TabSwitcherView: View {
    @ObservedObject var tabManager: TabManager
    let onClose: () -> Void
    @ObservedObject private var theme = AppTheme.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsSettings = false
    @State private var window: UIWindow?
    @StateObject private var reorderPacing = TabReorderPacing()

    /// 160pt minimum fits two columns on 375pt phones.
    private static let columns = [
        GridItem(.adaptive(minimum: 160, maximum: 280), spacing: 14),
    ]

    var body: some View {
        ZStack {
            theme.background(for: colorScheme)
                .ignoresSafeArea()

            ScrollView {
                Text(tabManager.tabs.isEmpty ? String(localized: "No Tabs") : tabManager.tabCountText)
                    .font(DS.Font.title)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, DS.Padding.m)

                LazyVGrid(columns: Self.columns, spacing: DS.Padding.m) {
                    ForEach(tabManager.tabs) { tab in
                        TabCard(
                            tab: tab,
                            isActive: tab.id == tabManager.activeTabID,
                            onSelect: {
                                tabManager.activeTabID = tab.id
                                onClose()
                            },
                            onClose: { tabManager.requestClose(tab, from: .closeButton) },
                        )
                        .tabMenuAndReorder(
                            tab,
                            in: tabManager,
                            pacing: reorderPacing,
                            preview: .card,
                            window: window,
                        )
                    }
                    newTabCard
                }
                .padding(DS.Padding.l)
                .tabReorderContainer(tabManager)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
        }
        .acceptsTabsFromOtherWindows(tabManager)
        // Present Settings over the switcher to avoid racing a switcher dismissal animation.
        .settingsPresentation(isPresented: $showsSettings)
        .background(WindowReader(window: $window))
    }

    private var newTabCard: some View {
        NewTabMenu(tabManager: tabManager, onOpen: onClose) {
            RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous)
                .strokeBorder(
                    theme.hairline(for: colorScheme),
                    style: StrokeStyle(lineWidth: 1, dash: [6, 4]),
                )
                .frame(height: 190)
                .overlay {
                    Image(systemName: "plus")
                        .font(DS.Font.symbol)
                        .foregroundColor(.secondary)
                }
                .contentShape(RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var bottomBar: some View {
        GlassBarContainer(spacing: DS.Padding.m) {
            HStack {
                Button(action: { showsSettings = true }) {
                    BarCircleGlyph("gearshape").barGlass(in: Circle())
                }
                .accessibilityLabel("Settings")

                Spacer(minLength: 8)

                if !tabManager.tabs.isEmpty {
                    Button(action: { requestCloseAll() }) {
                        Text("Close All")
                            .font(DS.Font.control)
                            .foregroundColor(.red)
                            .padding(.horizontal, DS.Padding.l)
                            .frame(height: 44)
                            .contentShape(Capsule())
                            .barGlass(in: Capsule())
                    }

                    Spacer(minLength: 8)
                }

                Button(action: onClose) {
                    Text("Done")
                        .font(DS.Font.controlEmphasis)
                        .padding(.horizontal, DS.Padding.l)
                        .frame(height: 44)
                        .contentShape(Capsule())
                        .barGlass(in: Capsule())
                }
            }
            .padding(.horizontal, DS.Padding.l)
            .padding(.top, DS.Padding.s)
            .bottomScreenMargin(DS.Padding.s, minimum: DS.Padding.l)
        }
        .buttonStyle(.borderless)
        .foregroundColor(.primary)
    }

    private func requestCloseAll() {
        guard tabManager.hasRunningPrograms else {
            tabManager.closeAll()
            return
        }
        SystemAlert(
            title: "Close All Tabs?",
            message: "This closes all tabs and stops everything running in them.",
            actions: [
                AlertAction("Cancel", role: .cancel),
                AlertAction("Close All", role: .destructive, isDefault: true) {
                    tabManager.closeAll()
                },
            ],
        ).present(in: window)
    }
}

/// Must not observe `tab`: context menus hang on the card and re-evaluating on retitle rebuilds an open menu.
private struct TabCard: View {
    let tab: TerminalTab
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @ObservedObject private var theme = AppTheme.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var textPreview = ""

    static let previewHeight: CGFloat = 156

    var body: some View {
        #if DEBUG
            let _ = BodyTrace.note("TabCard")
        #endif
        VStack(spacing: 0) {
            header
            TabCardPreview(tab: tab, textPreview: textPreview)
        }
        .background(theme.background(for: colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous)
                .strokeBorder(
                    isActive ? Color.accentColor : theme.hairline(for: colorScheme),
                    lineWidth: isActive ? 2 : 1,
                )
        }
        .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onAppear {
            if tab.previewImage == nil {
                textPreview = tab.snapshotPreview()
            }
        }
        .onReceive(tab.$previewImage.dropFirst()) { image in
            if image == nil {
                textPreview = tab.snapshotPreview()
            }
        }
    }

    private var header: some View {
        HStack(spacing: DS.Padding.xs) {
            VStack(alignment: .leading, spacing: 1) {
                ObservedTabTitle(tab: tab, font: .captionEmphasis)
                ObservedTabSubtitle(tab: tab)
            }
            // Expose tap selection to VoiceOver since the card uses `onTapGesture` and hides its preview.
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction { onSelect() }
            Spacer(minLength: 4)
            ObservedTabLockBadge(attributes: tab.attributes)
            TabCloseButton(action: onClose)
        }
        .padding(.horizontal, DS.Padding.m)
        .padding(.vertical, DS.Padding.s)
        .background(Color.primary.opacity(0.06))
    }
}

/// Observes `tab.previewImage` locally so `TabCard` stays non-observing.
private struct TabCardPreview: View {
    @ObservedObject var tab: TerminalTab
    let textPreview: String

    var body: some View {
        if let image = tab.previewImage {
            // Top-leading anchor keeps prompts and line starts visible when cropping wider surfaces.
            Color.clear
                .frame(height: TabCard.previewHeight)
                .overlay(alignment: .topLeading) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
                .accessibilityHidden(true)
        } else {
            Text(textPreview.isEmpty ? " " : textPreview)
                .font(.system(size: 7, design: .monospaced))
                .lineSpacing(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(DS.Padding.s)
                .clipped()
                .frame(height: TabCard.previewHeight)
                .accessibilityHidden(true)
        }
    }
}
