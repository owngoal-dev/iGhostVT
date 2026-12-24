//
//  SidebarListView.swift
//  iGhostVT
//

import AppKit
import Combine

/// The sidebar: a bare strip that moves the window, the tabs, New Tab right below them, and Settings at the bottom.
/// It draws no background of its own, so it is the same color as the terminal.
final class SidebarListView: NSView {
    private static let controlSize: CGFloat = 31
    private static let newTabHeight: CGFloat = 32

    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let header = WindowDragView()
    private let footer = WindowDragView()
    private let toggle: BarButton
    private let gear: BarButton
    private let rows: SidebarRowsView
    private let scrollView = NSScrollView()
    private let newTabRow = PlainButton(label: String(localized: "New Tab"))
    private var observations: Set<AnyCancellable> = []

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        rows = SidebarRowsView(tabManager: tabManager, interface: interface)
        toggle = BarButton(
            symbol: "sidebar.leading",
            label: String(localized: "Toggle Sidebar"),
            side: Self.controlSize,
        )
        gear = BarButton(symbol: "gearshape", label: String(localized: "Settings"), side: Self.controlSize)
        super.init(frame: .zero)
        wantsLayer = true

        for (button, action) in [(toggle, #selector(toggleSidebar)), (gear, #selector(showSettings))] {
            button.target = self
            button.action = action
            button.contentTintColor = .secondaryLabelColor
            button.refusesFirstResponder = true
        }
        header.addSubview(toggle)
        footer.addSubview(gear)

        scrollView.documentView = rows
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: DS.Padding.m, left: 0, bottom: 0, right: 0)

        fillNewTabRow()
        newTabRow.onPress = { [weak self] in self?.openNewTab() }
        for view in [scrollView, newTabRow, header, footer] {
            addSubview(view)
        }
        // A tab dragged past the last one, over New Tab or the bare end of the sidebar, still is over the list.
        registerForDraggedTypes(rows.registeredDraggedTypes)
        rows.unregisterDraggedTypes()

        rows.collapsedDevices = interface.sidebar.collapsedDevices
        rows.onArrange = { [weak self] in
            self?.rows.placeHeaders()
            self?.placeList()
        }
        observe()
        rows.update(nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    private func observe() {
        tabManager.didChange.sink { [weak self] motion in
            self?.rows.update(motion)
        }.store(in: &observations)
        interface.$sidebar.map(\.collapsedDevices).removeDuplicates().dropFirst().sink { [weak self] collapsed in
            self?.rows.collapsedDevices = collapsed
            self?.rows.update(.smooth)
        }.store(in: &observations)
        UserDefaults.observeChanges({ TabGrouping.isEnabled }) { [weak self] _ in
            self?.rows.update(.smooth)
        }.store(in: &observations)
        // The rows' own labels hear of it in no set order.
        DS.textSizeDidChange.receive(on: DispatchQueue.main).sink { [weak self] in
            self?.rows.update(nil)
        }.store(in: &observations)
        UserDefaults.observeChanges({ UserDefaults.standard.string(forKey: RemoteDeviceIdentity.chosenNameKey) }) {
            [weak self] _ in self?.rows.updateDeviceNames()
        }.store(in: &observations)
        // Published before the new list is there to be read.
        RemoteHostDirectory.shared.$paired.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.rows.updateDeviceNames()
        }.store(in: &observations)
    }

    private func fillNewTabRow() {
        let plus = GlyphView("plus", role: .labelEmphasis, color: .secondaryLabelColor)
        let text = StyledLabel(.label, color: .secondaryLabelColor)
        text.stringValue = String(localized: "New Tab")
        for view in [plus, text] {
            view.translatesAutoresizingMaskIntoConstraints = false
            newTabRow.addSubview(view)
            view.centerYAnchor.constraint(equalTo: newTabRow.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            plus.leadingAnchor.constraint(equalTo: newTabRow.leadingAnchor, constant: DS.Padding.m),
            plus.widthAnchor.constraint(equalToConstant: 12),
            text.leadingAnchor.constraint(equalTo: plus.trailingAnchor, constant: DS.Padding.s),
            text.trailingAnchor.constraint(lessThanOrEqualTo: newTabRow.trailingAnchor, constant: -DS.Padding.m),
        ])
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let side = Self.controlSize
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: TabStripView.height)
        header.place(
            toggle,
            leading: bounds.width - DS.Padding.s - side,
            y: (header.bounds.height - side) / 2,
            width: side,
            height: side,
        )
        let footerHeight = DS.Padding.s + side + DS.Padding.s
        footer.frame = NSRect(
            x: 0,
            y: bounds.height - footerHeight,
            width: bounds.width,
            height: footerHeight,
        )
        footer.place(gear, leading: DS.Padding.m, y: DS.Padding.s, width: side, height: side)
        placeList()
    }

    /// New Tab follows the last tab until the tabs no longer fit; then it stays at the bottom and only the tabs scroll,
    /// ending above it.
    private func placeList() {
        let top = header.frame.maxY, bottom = footer.frame.minY
        guard bottom > top else { return }
        // Another width lays the rows out again, and ends up here once more.
        rows.setFrameSize(NSSize(width: bounds.width, height: rows.frame.height))
        let content = DS.Padding.m + rows.contentHeight
        let room = bottom - DS.Padding.m - Self.newTabHeight - top
        let fits = content <= room
        scrollView.frame = NSRect(x: 0, y: top, width: bounds.width, height: fits ? bottom - top : room)
        rows.setFrameSize(NSSize(width: bounds.width, height: rows.contentHeight))
        newTabRow.frame = backingAlignedRect(
            NSRect(
                x: DS.Padding.m,
                y: top + min(content, room),
                width: bounds.width - DS.Padding.m * 2,
                height: Self.newTabHeight,
            ),
            options: .alignAllEdgesNearest,
        )
    }

    // MARK: - What is dragged in

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        rows.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        rows.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        rows.draggingExited(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        rows.draggingEnded(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        rows.performDragOperation(sender)
    }

    // MARK: - Actions

    @objc private func toggleSidebar() {
        interface.showsSidebar.toggle()
    }

    @objc private func showSettings() {
        SettingsWindow.open(showing: nil)
    }

    private func openNewTab() {
        NewTabPopover.open(
            from: newTabRow,
            edge: isRightToLeft ? .minX : .maxX,
            tabManager: tabManager,
            scope: .allDevices,
            onOpen: {},
        )
    }
}
