//
//  SidebarRowsView.swift
//  iGhostVT
//

import AppKit
import Combine

/// The sidebar's tabs, under the names of their devices while they are grouped by device.
final class SidebarRowsView: TabListView {
    static let inset = DS.Padding.m
    private static let spacing: CGFloat = 2

    /// How far down the last row reaches, with the gap under it.
    private(set) var contentHeight: CGFloat = 0
    var collapsedDevices: Set<String> = []

    private var headers: [String: SidebarGroupHeader] = [:]
    /// In the order they show.
    private var groups: [TabGrouping.Group<TerminalTab>] = []
    private var showsHeaders: Bool {
        groups.count > 1
    }

    override init(tabManager: TabManager, interface: WindowInterfaceState) {
        super.init(tabManager: tabManager, interface: interface)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
    }

    override func makeItem() -> TabListItemView {
        SidebarTabRow(tabManager: tabManager, interface: interface)
    }

    override func update(_ motion: TabMotion?) {
        let tabs = tabManager.tabs
        groups = TabGrouping.isEnabled
            ? TabGrouping.groups(tabs, hostID: \.remoteHostID)
            : [TabGrouping.Group(hostID: nil, items: tabs)]
        updateHeaders(motion)
        super.update(motion)
        for case let row as SidebarTabRow in items.values {
            row.showsDevice = !showsHeaders
        }
    }

    private func updateHeaders(_ motion: TabMotion?) {
        let shown = showsHeaders ? groups : []
        var removed = headers
        for group in shown {
            let header = removed.removeValue(forKey: group.key) ?? {
                let header = SidebarGroupHeader(
                    hostID: group.hostID,
                    groupKey: group.key,
                    tabManager: tabManager,
                    interface: interface,
                )
                header.isHidden = true
                addSubview(header)
                headers[group.key] = header
                return header
            }()
            header.show(group.items, isCollapsed: collapsedDevices.contains(group.key), animated: motion != nil)
        }
        for (key, header) in removed {
            headers[key] = nil
            header.removeFromSuperview()
        }
    }

    override func arrange(_ tabs: [TerminalTab]) -> [UUID: NSRect] {
        let width = bounds.width - Self.inset * 2
        let rowHeight = SidebarTabRow.height
        var frames: [UUID: NSRect] = [:]
        var y: CGFloat = 0
        // `tabs` may hold one of another window's, so its groups can differ from the ones that have a header.
        let isGrouped = showsHeaders
        let arranged = isGrouped
            ? TabGrouping.groups(tabs, hostID: \.remoteHostID)
            : [TabGrouping.Group(hostID: nil, items: tabs)]
        for group in arranged {
            if isGrouped, let header = headers[group.key] {
                y += y > 0 ? DS.Padding.s : 0
                header.top = y
                y += SidebarGroupHeader.height + Self.spacing
                guard !collapsedDevices.contains(group.key) else { continue }
            }
            for tab in group.items {
                frames[tab.id] = NSRect(x: Self.inset, y: y, width: width, height: rowHeight)
                y += rowHeight + Self.spacing
            }
        }
        contentHeight = y
        for header in headers.values where header.isHidden {
            placeHeader(header)
            header.isHidden = false
        }
        return frames
    }

    /// Call inside the animation that moves the rows.
    func placeHeaders() {
        headers.values.forEach(placeHeader)
    }

    private func placeHeader(_ header: SidebarGroupHeader) {
        let width = bounds.width - Self.inset * 2
        place(header, leading: Self.inset, y: header.top, width: width, height: SidebarGroupHeader.height)
        header.layoutSubtreeIfNeeded()
    }

    /// A device was renamed.
    func updateDeviceNames() {
        headers.values.forEach { $0.updateName() }
    }

    override func accessibilityOrder() -> [NSView] {
        guard showsHeaders else { return super.accessibilityOrder() }
        return groups.flatMap { group -> [NSView] in
            let rows = group.items.compactMap { frames[$0.id] == nil ? nil : items[$0.id] }
            return (headers[group.key].map { [$0] } ?? []) + rows
        }
    }
}

/// A tab in the sidebar.
private final class SidebarTabRow: TabListItemView {
    private static let slotSize: CGFloat = 18
    private static let lineSpacing: CGFloat = 1.5

    @MainActor
    static var height: CGFloat {
        let title = DS.font(.labelEmphasis), subtitle = DS.font(.caption)
        return ceil(title.boundingRectForFont.height) + lineSpacing + ceil(subtitle.boundingRectForFont.height)
            + DS.Padding.s * 2
    }

    var showsDevice = true {
        didSet { subtitle.showsDevice = showsDevice }
    }

    private let selection = PlateView(radius: DS.Radius.m, fill: .selectionFill)
    private var title = TabTitleLabel(.label)
    private let subtitle = TabSubtitleLabel()

    override init(tabManager: TabManager, interface: WindowInterfaceState) {
        super.init(tabManager: tabManager, interface: interface)
        title.alignToLeadingEdge()
        subtitle.alignToLeadingEdge()
        selection.isHidden = true
        for view in [selection, title, subtitle, lockBadge, closeButton] {
            addSubview(view)
        }
    }

    override func show(_ tab: TerminalTab) {
        super.show(tab)
        title.tab = tab
        subtitle.tab = tab
    }

    override func activeStateDidChange() {
        selection.isHidden = !isActive
        // A label keeps the role it was made with.
        title.removeFromSuperview()
        title = TabTitleLabel(isActive ? .labelEmphasis : .label)
        title.alignToLeadingEdge()
        title.tab = tab
        addSubview(title)
        needsLayout = true
    }

    /// The lock takes the close button's place: a locked tab closes from its menu.
    override func lockDidChange(_ lock: TabLock?) {
        closeButton.isHidden = lock != nil
        super.lockDidChange(lock)
    }

    override var spokenParts: [String] {
        guard let tab, !showsDevice else { return super.spokenParts }
        return [TitleGlyphs.asText(tab.displayTitle), tab.directoryName ?? ""]
    }

    override func layout() {
        super.layout()
        selection.frame = bounds
        let slot = Self.slotSize
        let trailing = bounds.width - DS.Padding.m - slot
        place(closeButton, leading: trailing, y: (bounds.height - slot) / 2, width: slot, height: slot)
        let badge = lockBadge.intrinsicContentSize
        place(
            lockBadge,
            leading: trailing + (slot - badge.width) / 2,
            y: (bounds.height - badge.height) / 2,
            width: badge.width,
            height: badge.height,
        )
        let width = trailing - DS.Padding.s - DS.Padding.m
        let titleHeight = title.intrinsicContentSize.height, subtitleHeight = subtitle.intrinsicContentSize.height
        let top = (bounds.height - titleHeight - Self.lineSpacing - subtitleHeight) / 2
        place(title, leading: DS.Padding.m, y: top, width: width, height: titleHeight)
        place(
            subtitle,
            leading: DS.Padding.m,
            y: top + titleHeight + Self.lineSpacing,
            width: width,
            height: subtitleHeight,
        )
    }
}

/// The name of a device above its tabs. It folds them away, and opens another one there.
private final class SidebarGroupHeader: FlippedView {
    private static let addSize: CGFloat = 18
    static let height = addSize + DS.Padding.xs * 2

    /// Where it goes in the list.
    var top: CGFloat = 0

    private let hostID: String?
    private let groupKey: String
    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let background = PlateView(radius: DS.Radius.m, fill: .selectionFill)
    private let name = StyledLabel(.captionEmphasis, color: .secondaryLabelColor)
    private let count = StyledLabel(.caption, color: .secondaryLabelColor)
    private let status = GlyphView("arrow.triangle.2.circlepath", role: .caption, color: .secondaryLabelColor)
    private let chevron = GlyphView("chevron.right", role: .captionEmphasis, color: .secondaryLabelColor)
    private let addButton = GlyphButton("plus", label: String(localized: "New Tab"))
    private let watcher = SidebarGroupStatusWatcher()
    private var watched: [ObjectIdentifier] = []
    private var trouble: AnyCancellable?
    private var isCollapsed = false
    private var tabCount = 0
    private var isPressed = false

    init(hostID: String?, groupKey: String, tabManager: TabManager, interface: WindowInterfaceState) {
        self.hostID = hostID
        self.groupKey = groupKey
        self.tabManager = tabManager
        self.interface = interface
        super.init(frame: .zero)
        wantsLayer = true
        for view in [background, name, count, status, chevron, addButton] {
            addSubview(view)
        }
        addButton.onPress = { [weak self] in self?.openNewTab() }
        trouble = watcher.$trouble.sink { [weak self] in self?.show($0) }
        updateName()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - State

    func show(_ tabs: [TerminalTab], isCollapsed: Bool, animated: Bool) {
        self.isCollapsed = isCollapsed
        tabCount = tabs.count
        count.stringValue = String(tabs.count)
        count.isHidden = !isCollapsed
        background.isHidden = !(isCollapsed && tabs.contains { $0.id == tabManager.activeTabID })
        chevron.setSymbol(isCollapsed ? "chevron.right" : "chevron.down", animated: animated)
        // Watching again starts over, so only for other tabs.
        let stores = tabs.map(\.store), identities = stores.map(ObjectIdentifier.init)
        if watched != identities {
            watched = identities
            watcher.watch(stores)
        }
        needsLayout = true
    }

    func updateName() {
        name.stringValue = if let hostID {
            RemoteHostDirectory.shared.paired.first { $0.id == hostID }?.displayName ?? String(localized: "Remote")
        } else {
            RemoteDeviceIdentity.deviceName
        }
        needsLayout = true
    }

    private func show(_ trouble: SidebarGroupStatusWatcher.Trouble?) {
        status.isHidden = trouble == nil
        switch trouble {
        case let .failed(reason):
            status.setSymbol("exclamationmark.triangle.fill", animated: false)
            status.contentTintColor = .systemOrange
            status.setAccessibilityLabel(reason)
        case .connecting:
            status.setSymbol("arrow.triangle.2.circlepath", animated: false)
            status.contentTintColor = .secondaryLabelColor
            status.setAccessibilityLabel(String(localized: "Connecting…"))
        case nil:
            break
        }
        status.setAccessibilityElement(trouble != nil)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        func center(_ view: NSView, _ leading: CGFloat, width: CGFloat? = nil) {
            let size = view.intrinsicContentSize
            place(
                view,
                leading: leading,
                y: (bounds.height - size.height) / 2,
                width: width ?? size.width,
                height: size.height,
            )
        }
        var trailing = bounds.width - DS.Padding.m - Self.addSize
        place(addButton, leading: trailing, y: DS.Padding.xs, width: Self.addSize, height: Self.addSize)
        trailing -= DS.Padding.xs + chevron.intrinsicContentSize.width
        center(chevron, trailing)
        let extras = [count, status].filter { !$0.isHidden }
        let extrasWidth = extras.reduce(0) { $0 + DS.Padding.s + $1.intrinsicContentSize.width }
        let nameWidth = min(name.intrinsicContentSize.width, trailing - DS.Padding.s - extrasWidth - DS.Padding.m)
        center(name, DS.Padding.m, width: nameWidth)
        var leading = DS.Padding.m + nameWidth
        for view in extras {
            center(view, leading + DS.Padding.s)
            leading += DS.Padding.s + view.intrinsicContentSize.width
        }
    }

    // MARK: - Pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === addButton ? hit : self
    }

    override func mouseDown(with _: NSEvent) {
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isPressed else { return }
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            interface.toggleDeviceCollapsed(groupKey)
        }
    }

    private func openNewTab() {
        NewTabPopover.open(
            from: addButton,
            edge: addButton.isFlipped ? .maxY : .minY,
            tabManager: tabManager,
            scope: .device(hostID: hostID),
            onOpen: { [interface, groupKey] in interface.expandDevice(groupKey) },
        )
    }

    // MARK: - VoiceOver

    override func accessibilityLabel() -> String? {
        name.stringValue
    }

    override func accessibilityValue() -> Any? {
        let state = isCollapsed ? String(localized: "Collapsed") : String(localized: "Expanded")
        return state + ", " + String(localized: "\(tabCount) Tabs")
    }

    override func accessibilityChildren() -> [Any]? {
        status.isHidden ? [addButton] : [status, addButton]
    }

    override func accessibilityPerformPress() -> Bool {
        interface.toggleDeviceCollapsed(groupKey)
        return true
    }
}
