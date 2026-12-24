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
    private let table: SidebarTableView
    private let scrollView = NSScrollView()
    private let newTabRow = PlainButton(label: String(localized: "New Tab"))
    private var observations: Set<AnyCancellable> = []

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        table = SidebarTableView(tabManager: tabManager, interface: interface)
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

        scrollView.documentView = table
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: DS.Padding.m, left: 0, bottom: 0, right: 0)

        fillNewTabRow()
        newTabRow.onPress = { [weak self] in self?.openNewTab() }
        for view in [scrollView, newTabRow, header, footer] {
            addSubview(view)
        }

        tabManager.didChange.sink { [weak self] motion in
            self?.update(motion)
        }.store(in: &observations)
        interface.$sidebar.map(\.collapsedDevices).removeDuplicates().dropFirst().sink { [weak self] collapsed in
            self?.table.collapsedDevices = collapsed
            self?.update(.smooth)
        }.store(in: &observations)
        UserDefaults.observeChanges({ TabGrouping.isEnabled }) { [weak self] _ in
            self?.update(.smooth)
        }.store(in: &observations)
        UserDefaults.observeChanges({ UserDefaults.standard.integer(forKey: InterfaceTextSize.key) }) { [weak self] _ in
            self?.table.textSizeDidChange()
            self?.needsLayout = true
        }.store(in: &observations)
        table.onExtraHeightChange = { [weak self] in
            DS.animate(.smooth) { self?.placeList() }
        }
        table.collapsedDevices = interface.sidebar.collapsedDevices
        table.update(animated: false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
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

    private func update(_ motion: TabMotion?) {
        guard bounds.width > 0 else {
            table.update(animated: false)
            needsLayout = true
            return
        }
        TabMotion.run(motion) {
            self.table.update(animated: motion != nil)
            self.placeList()
        }
    }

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
        let top = header.frame.maxY
        let bottom = footer.frame.minY
        let end = top + DS.Padding.m + table.contentHeight
        let lowest = bottom - DS.Padding.m - Self.newTabHeight
        let fits = end <= lowest
        let row = NSRect(
            x: DS.Padding.m,
            y: min(end, lowest),
            width: bounds.width - DS.Padding.m * 2,
            height: Self.newTabHeight,
        )
        newTabRow.frame = backingAlignedRect(row, options: .alignAllEdgesNearest)
        scrollView.frame = NSRect(
            x: 0,
            y: top,
            width: bounds.width,
            height: max(0, (fits ? bottom : lowest) - top),
        )
        scrollView.verticalScrollElasticity = fits ? .none : .allowed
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
