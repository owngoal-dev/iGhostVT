import Combine
import SwiftUI

struct SidebarView: View {
    @ObservedObject var tabManager: TabManager
    @ObservedObject var interface: WindowInterfaceState
    let bottomGap: CGFloat?
    /// How far up from the sidebar's bottom edge the keyboard or its accessory bar reaches.
    let keyboardCover: CGFloat
    let onShowSettings: () -> Void
    @ObservedObject private var theme = AppTheme.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var window: UIWindow?
    @State private var footerHeight: CGFloat = 0
    @StateObject private var reorderPacing = TabReorderPacing()
    @Environment(\.windowControlsLeading) private var windowControlsLeading
    @AppStorage(TabGrouping.key) private var groupsByDevice = false

    var body: some View {
        VStack(spacing: 0) {
            #if targetEnvironment(macCatalyst)
                WindowDragRegion()
                    .frame(height: CatalystWindowChrome.titleBarHeight)
                    .overlay(alignment: .trailing) {
                        toggle
                            .padding(.horizontal, DS.Padding.s)
                    }
            #else
                header
                    .padding(.leading, windowControlsLeading)
            #endif

            ScrollView {
                let groups = (TabGrouping.isAvailable && groupsByDevice)
                    ? TabGrouping.groups(tabManager.tabs, hostID: \.remoteHostID)
                    : [TabGrouping.Group(hostID: nil, items: tabManager.tabs)]
                let showsHeaders = groups.count > 1
                // Non-lazy stack keeps every row's drag/drop hooks mounted during reorder.
                VStack(spacing: 2) {
                    ForEach(groups, id: \.key) { group in
                        let isCollapsed = showsHeaders && interface.isDeviceCollapsed(group.key)
                        if showsHeaders {
                            SidebarGroupHeader(
                                tabManager: tabManager,
                                hostID: group.hostID,
                                tabs: group.items,
                                isCollapsed: isCollapsed,
                                holdsActiveTab: group.items.contains { $0.id == tabManager.activeTabID },
                                onToggle: { interface.toggleDeviceCollapsed(group.key) },
                                onOpen: { interface.expandDevice(group.key) },
                            )
                            .padding(.top, group.key == groups.first?.key ? 0 : DS.Padding.s)
                        }
                        if !isCollapsed {
                            ForEach(group.items) { tab in
                                SidebarRow(
                                    tab: tab,
                                    isActive: tab.id == tabManager.activeTabID,
                                    showsDevice: !showsHeaders,
                                    onSelect: { tabManager.activeTabID = tab.id },
                                    onClose: { tabManager.requestClose(tab, from: .closeButton) },
                                )
                                .onMiddleClick { tabManager.requestClose(tab, from: .middleClick) }
                                .tabMenuAndReorder(
                                    tab,
                                    in: tabManager,
                                    pacing: reorderPacing,
                                    preview: .row,
                                    window: window
                                )
                            }
                        }
                    }

                    NewTabMenu(tabManager: tabManager, popoverArrowEdge: .leading) {
                        HStack(spacing: DS.Padding.s) {
                            Image(systemName: "plus")
                                .font(DS.Font.labelEmphasis)
                                .frame(width: 16)
                            Text("New Tab")
                                .font(DS.Font.label)
                            Spacer()
                        }
                        .foregroundColor(.secondary)
                        .padding(.horizontal, DS.Padding.m)
                        .padding(.vertical, DS.Padding.m)
                        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(DS.Padding.m)
                .frame(maxWidth: .infinity)
                .tabReorderContainer(tabManager)
                .animation(DS.Motion.smooth, value: interface.collapsedDevices)
                // The sidebar keeps its height under the keyboard, so the list scrolls clear of it instead. Room inside
                // the list, unlike an inset, never makes the sidebar taller than a short window.
                .padding(.bottom, keyboardCover > 0 ? max(0, keyboardCover - footerHeight) : 0)
            }

            footer
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { footerHeight = proxy.size.height }
                            .onChange(of: proxy.size.height) { footerHeight = $0 }
                    },
                )
        }
        .background(WindowReader(window: $window))
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(theme.hairline(for: colorScheme).opacity(0.5))
                .frame(width: 1)
                .ignoresSafeArea()
        }
    }

    private var header: some View {
        HStack(spacing: DS.Padding.s) {
            Text(verbatim: AppEdition.displayName)
                .font(DS.Font.title)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, DS.Padding.s)
            Spacer()
            toggle
        }
        .padding(.horizontal, DS.Padding.s)
        .padding(.vertical, DS.Padding.s)
        .frame(maxWidth: .infinity)
    }

    private var toggle: some View {
        SidebarToggleButton(showsSidebar: $interface.showsSidebar)
            .foregroundColor(.secondary)
    }

    private var footer: some View {
        HStack {
            settingsButton
            Spacer()
        }
        .padding(.horizontal, DS.Padding.m)
        .padding(.top, DS.Padding.s)
        .padding(.bottom, bottomGap ?? DS.Padding.s)
        .frame(maxWidth: .infinity)
        .background(WindowDragRegion())
    }

    /// With `bottomGap`, size the layout slot to the glyph so the gap measures from the icon while keeping a 40pt hit target.
    private var settingsButton: some View {
        gearGlyph
            .hidden()
            .frame(width: 40, height: bottomGap == nil ? 40 : nil)
            .overlay {
                Button(action: onShowSettings) {
                    gearGlyph
                        .foregroundColor(.secondary)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
            }
    }

    private var gearGlyph: some View {
        Image(systemName: "gearshape")
            .font(DS.Font.control)
    }
}

/// Must not observe `tab`: context menus hang on the row and re-evaluating on retitle rebuilds an open menu.
private struct SidebarRow: View {
    let tab: TerminalTab
    let isActive: Bool
    let showsDevice: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    private var titleFont: DS.Font {
        isActive ? .labelEmphasis : .label
    }

    var body: some View {
        #if DEBUG
            let _ = BodyTrace.note("SidebarRow")
        #endif
        Button(action: onSelect) {
            HStack(spacing: DS.Padding.s) {
                VStack(alignment: .leading, spacing: 2) {
                    ObservedTabTitle(tab: tab, font: titleFont)
                    ObservedTabSubtitle(tab: tab, showsDevice: showsDevice)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                SidebarRowTrailingSlot(attributes: tab.attributes, onClose: onClose)
            }
            .padding(.horizontal, DS.Padding.m)
            .padding(.vertical, DS.Padding.s)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous)
                    .fill(isActive ? Color.primary.opacity(0.12) : Color.clear),
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        #if !targetEnvironment(macCatalyst)
            .sidebarRowSwipe(tab.attributes, onClose: onClose)
        #endif
    }
}

private struct SidebarRowTrailingSlot: View {
    @ObservedObject var attributes: TabAttributes
    let onClose: () -> Void

    var body: some View {
        if let lock = attributes.lock {
            TabLockBadge(lock: lock)
                .frame(width: 24, height: 24)
        } else if !closesBySwipe {
            TabCloseButton(action: onClose)
        }
    }

    private var closesBySwipe: Bool {
        #if targetEnvironment(macCatalyst)
            false
        #else
            SidebarRowSwipe.isAvailable
        #endif
    }
}

private struct SidebarGroupHeader: View {
    let tabManager: TabManager
    let hostID: String?
    let tabs: [TerminalTab]
    let isCollapsed: Bool
    let holdsActiveTab: Bool
    let onToggle: () -> Void
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: DS.Padding.xs) {
            Button(action: onToggle) {
                HStack(spacing: DS.Padding.s) {
                    SidebarGroupName(hostID: hostID)
                    if isCollapsed {
                        Text(verbatim: String(tabs.count))
                            .font(DS.Font.caption)
                            .accessibilityHidden(true)
                    }
                    SidebarGroupStatus(stores: tabs.map(\.store))
                    Spacer(minLength: DS.Padding.s)
                    Image(systemName: "chevron.right")
                        .font(DS.Font.captionEmphasis)
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                        .accessibilityHidden(true)
                }
                .foregroundColor(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(
                (isCollapsed ? Text("Collapsed") : Text("Expanded"))
                    + Text(verbatim: ", ")
                    + Text("\(tabs.count) Tabs"),
            )

            NewTabMenu(tabManager: tabManager, scope: .device(hostID: hostID), onOpen: onOpen) {
                Image(systemName: "plus")
                    .font(DS.Font.captionEmphasis)
                    .foregroundColor(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, DS.Padding.m)
        .padding(.vertical, DS.Padding.xs)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous)
                .fill(isCollapsed && holdsActiveTab ? Color.primary.opacity(0.12) : Color.clear),
        )
    }
}

/// Observes device-name changes locally so renames don't re-render rows and rebuild open context menus.
private struct SidebarGroupName: View {
    let hostID: String?
    @ObservedObject private var remoteHosts = RemoteHostDirectory.shared
    /// Observed solely to trigger redraws when this device is renamed in Settings.
    @AppStorage(RemoteDeviceIdentity.chosenNameKey) private var chosenName: String?

    var body: some View {
        Text(verbatim: name)
            .font(DS.Font.captionEmphasis)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var name: String {
        guard let hostID else {
            return RemoteDeviceIdentity.deviceName
        }
        return remoteHosts.paired.first { $0.id == hostID }?.displayName ?? String(localized: "Remote")
    }
}

private struct SidebarGroupStatus: View {
    let stores: [TerminalSessionStore]
    @StateObject private var watcher = SidebarGroupStatusWatcher()

    var body: some View {
        indicator
            .onAppear { watcher.watch(stores) }
            .onChange(of: stores.map(ObjectIdentifier.init)) { _ in watcher.watch(stores) }
    }

    @ViewBuilder
    private var indicator: some View {
        switch watcher.trouble {
        case let .failed(reason)?:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(DS.Font.caption)
                .foregroundColor(.orange)
                .accessibilityLabel(Text(verbatim: reason))
        case .connecting?:
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(DS.Font.caption)
                .accessibilityLabel("Connecting…")
        case nil:
            EmptyView()
        }
    }
}

/// Subscribes only when the group's store list changes (subscribing in `body` would loop on `$status`'s initial emit).
@MainActor
private final class SidebarGroupStatusWatcher: ObservableObject {
    enum Trouble: Equatable {
        case connecting
        case failed(String)
    }

    @Published private(set) var trouble: Trouble?
    private var subscription: AnyCancellable?

    func watch(_ stores: [TerminalSessionStore]) {
        subscription = Publishers.MergeMany(stores.map { $0.$status.map { _ in () } })
            // `$status` publishes on willSet: read the updated value on the next run-loop turn.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                MainActor.assumeIsolated { self?.update(stores) }
            }
        update(stores)
    }

    private func update(_ stores: [TerminalSessionStore]) {
        let statuses = stores.map(\.status)
        let failure = statuses.lazy.compactMap { status -> String? in
            if case let .failed(reason) = status {
                return reason
            }
            return nil
        }.first
        let found: Trouble? = if let failure {
            .failed(failure)
        } else if statuses.contains(.connecting) {
            .connecting
        } else {
            nil
        }
        if found != trouble {
            trouble = found
        }
    }
}
