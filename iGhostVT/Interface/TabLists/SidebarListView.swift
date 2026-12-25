//
//  SidebarListView.swift
//  iGhostVT
//

import Combine
import UIKit

/// The sidebar: the app's name, one row per tab with New Tab after them, and the settings button.
final class SidebarListView: UIView {
    struct Insets: Equatable {
        var top: CGFloat = 0
        /// Room for the window controls beside the app's name.
        var leading: CGFloat = 0
        var safeBottom: CGFloat = 0
        /// Measured from the settings glyph; nil keeps a fixed margin under the whole button.
        var bottomGap: CGFloat?
        /// How much higher the settings button sits over an accessory bar.
        var footerLift: CGFloat = 0
        /// How far the keyboard or its accessory bar reaches above `safeBottom`.
        var listCover: CGFloat = 0
    }

    var insets = Insets() {
        didSet {
            guard insets != oldValue else { return }
            setNeedsLayout()
            // Moves with whatever animation the change came in.
            layoutIfNeeded()
        }
    }

    private let tabManager: TabManager
    private let interface: WindowInterfaceState

    private let name = StyledLabel(.title)
    /// Keeps New Tab, which moves with the rows, from going over the header when they are pulled up.
    private let list = UIView()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let newTabBar = UIView()
    private let newTabButton = TextSizedButton(type: .custom)
    private let toggle: BarButton
    private let settingsButton: BarButton
    private let hairline = UIView()

    private lazy var dataSource = UITableViewDiffableDataSource<Int, UUID>(
        tableView: tableView,
    ) { [weak self] tableView, indexPath, id in
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellID, for: indexPath)
        if let self, let cell = cell as? SidebarTabCell, let tab = tab(id) {
            configure(cell, for: tab)
        }
        return cell
    }

    private static let cellID = "tab"

    private lazy var tabDrop = TabListDrop(tabManager: tabManager)
    /// A tab of another window is held over the list, which opens a gap for it.
    private var makesRoomForTab = false {
        didSet {
            guard makesRoomForTab != oldValue else { return }
            DS.animate(.snappy) { self.placeNewTab() }
        }
    }

    private var rowCount = 0
    private var layoutInput = SidebarLayout.Input()
    /// Over the list now.
    private weak var dropSession: UIDropSession?
    private var observations: Set<AnyCancellable> = []

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        toggle = Self.button(
            "sidebar.leading",
            label: String(localized: "Toggle Sidebar"),
        ) { [weak interface] in
            interface?.showsSidebar.toggle()
        }
        settingsButton = Self.button(
            "gearshape",
            label: String(localized: "Settings"),
        ) { [weak interface] in
            interface?.showsSettingsSheet = true
        }
        super.init(frame: .zero)
        clipsToBounds = true
        name.text = AppEdition.displayName
        name.accessibilityTraits = .header
        addSubview(name)
        addSubview(toggle)
        buildList()
        buildNewTab()
        addSubview(settingsButton)
        hairline.alpha = 0.5
        hairline.isUserInteractionEnabled = false
        addSubview(hairline)

        showTheme()
        showTabs(animated: false)
        tabManager.didChange.sink { [weak self] in self?.tabsDidChange($0) }.store(in: &observations)
        AppTheme.shared.didChange.sink { [weak self] in self?.showTheme() }.store(in: &observations)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Parts

    private static func button(_ symbol: String, label: String, action: @escaping () -> Void) -> BarButton {
        let button = BarButton(symbol: symbol, label: label, side: SidebarLayout.buttonSide, hasGlass: false)
        // Quieter than the bars' own, which are in the label's color and fade when pressed.
        button.configuration?.imageColorTransformer = UIConfigurationColorTransformer { color in
            color.cgColor.alpha < 1 ? .tertiaryLabel : .secondaryLabel
        }
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        // `layoutSubviews` places it, at the size its own constraints ask for.
        button.translatesAutoresizingMaskIntoConstraints = true
        button.frame.size = CGSize(width: SidebarLayout.buttonSide, height: SidebarLayout.buttonSide)
        return button
    }

    private func buildList() {
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.rowHeight = SidebarTabCell.height
        tableView.estimatedRowHeight = 0
        tableView.sectionHeaderTopPadding = 0
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.register(SidebarTabCell.self, forCellReuseIdentifier: Self.cellID)
        tableView.delegate = self
        tableView.dragDelegate = self
        tableView.dropDelegate = self
        // Off by default on a phone.
        tableView.dragInteractionEnabled = true
        // A focused row would take a hardware keyboard from the terminal.
        tableView.allowsFocus = false
        dataSource.defaultRowAnimation = .fade
        list.clipsToBounds = true
        list.addSubview(tableView)
        addSubview(list)
    }

    private func buildNewTab() {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "plus")
        configuration.title = String(localized: "New Tab")
        configuration.baseForegroundColor = .secondaryLabel
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var attributes = $0
            attributes.font = DS.font(.label)
            return attributes
        }
        newTabButton.configuration = configuration
        newTabButton.configurationUpdateHandler = { button in
            let symbol = DS.symbolConfiguration(.labelEmphasis)
            // The glyph sits in the middle of a 16 pt slot, so the title starts at the same place at any text size.
            let slack = (DS.Padding.l - (UIImage(systemName: "plus", withConfiguration: symbol)?.size.width ?? 0)) / 2
            button.configuration?.preferredSymbolConfigurationForImage = symbol
            button.configuration?.imagePadding = DS.Padding.s + slack
            button.configuration?.contentInsets = NSDirectionalEdgeInsets(
                top: DS.Padding.m,
                leading: DS.Padding.m + slack,
                bottom: DS.Padding.m,
                trailing: DS.Padding.m,
            )
        }
        newTabButton.contentHorizontalAlignment = .leading
        newTabButton.accessibilityLabel = String(localized: "New Tab")
        NewTabControl.attach(to: newTabButton, tabManager: tabManager, onOpen: {})
        newTabBar.addSubview(newTabButton)
        list.addSubview(newTabBar)
    }

    private func showTheme() {
        let background = AppTheme.shared.backgroundColor
        backgroundColor = background
        // A row that comes or goes does not show through New Tab.
        newTabBar.backgroundColor = background
        hairline.backgroundColor = AppTheme.shared.hairlineColor
        for view in [name, toggle, newTabButton, settingsButton] {
            view.followThemeLook(traitCollection)
        }
        for cell in tableView.visibleCells {
            (cell as? SidebarTabCell)?.showTheme()
        }
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutInput = SidebarLayout.Input(
            height: bounds.height,
            top: insets.top,
            safeBottom: insets.safeBottom,
            bottomGap: insets.bottomGap,
            footerLift: insets.footerLift,
            listCover: insets.listCover,
            headerHeight: max(SidebarLayout.buttonSide, DS.font(.title).lineHeight) + 2 * DS.Padding.s,
            glyphHeight: UIImage(
                systemName: "gearshape",
                withConfiguration: DS.symbolConfiguration(.control),
            )?.size.height ?? 0,
            newTabHeight: (DS.font(.label).lineHeight + 2 * DS.Padding.m).rounded(.up),
        )
        let layout = layout
        let side = SidebarLayout.buttonSide
        let nameHeight = DS.font(.title).lineHeight.rounded(.up)
        // In line with the rows' names, unless something is in the way there.
        let nameStart = max(2 * DS.Padding.m, 2 * DS.Padding.s + insets.leading)
        name.frame = mirrored(CGRect(
            x: nameStart,
            y: insets.top + (layoutInput.headerHeight - nameHeight) / 2,
            width: max(0, bounds.width - nameStart - side - 2 * DS.Padding.s),
            height: nameHeight,
        ))
        toggle.frame = mirrored(CGRect(
            x: bounds.width - DS.Padding.s - side,
            y: insets.top + (layoutInput.headerHeight - side) / 2,
            width: side,
            height: side,
        ))
        list.frame = CGRect(
            x: 0,
            y: layout.listTop,
            width: bounds.width,
            height: layout.listBottom - layout.listTop,
        )
        tableView.frame = list.bounds
        if tableView.contentInset.bottom != layout.listBottomInset {
            tableView.contentInset.bottom = layout.listBottomInset
        }
        tableView.verticalScrollIndicatorInsets.bottom = layout.listBottomInset
        // Has it ask for the height again, unless that would upset the gap open for a dragged tab.
        if dropSession == nil, tableView.rectForFooter(inSection: 0).height != layout.listFooterHeight {
            UIView.performWithoutAnimation { tableView.performBatchUpdates(nil) }
        }
        settingsButton.frame = mirrored(CGRect(
            x: DS.Padding.m,
            y: layout.settingsCenter - side / 2,
            width: side,
            height: side,
        ))
        hairline.frame = mirrored(CGRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height))
        placeNewTab()
    }

    /// `frame`, given from the leading edge.
    private func mirrored(_ frame: CGRect) -> CGRect {
        guard effectiveUserInterfaceLayoutDirection == .rightToLeft else { return frame }
        return CGRect(x: bounds.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
    }

    private var layout: SidebarLayout {
        var input = layoutInput
        input.rowsHeight = CGFloat(rowCount + (makesRoomForTab ? 1 : 0)) * tableView.rowHeight
        input.scrolled = tableView.contentOffset.y
        return SidebarLayout(input)
    }

    /// New Tab follows the last row.
    private func placeNewTab() {
        let layout = layout
        newTabBar.frame = CGRect(
            x: 0,
            y: layout.newTabTop - layout.listTop,
            width: bounds.width,
            height: layoutInput.newTabHeight + SidebarLayout.listPadding,
        )
        newTabButton.frame = CGRect(
            x: DS.Padding.m,
            y: 0,
            width: max(0, bounds.width - 2 * DS.Padding.m),
            height: layoutInput.newTabHeight,
        )
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) {
            showTheme()
        }
        if traitCollection.preferredContentSizeCategory != previous?.preferredContentSizeCategory {
            tableView.rowHeight = SidebarTabCell.height
            tableView.reloadData()
            setNeedsLayout()
        }
    }

    // MARK: - Tabs

    private func tab(_ id: UUID) -> TerminalTab? {
        tabManager.tabs.first { $0.id == id }
    }

    private func tab(at indexPath: IndexPath) -> TerminalTab? {
        dataSource.itemIdentifier(for: indexPath).flatMap(tab(_:))
    }

    private func configure(_ cell: SidebarTabCell, for tab: TerminalTab) {
        cell.show(tab, isActive: tab.id == tabManager.activeTabID)
        cell.onClose = { [weak self, weak tab] in
            guard let self, let tab else { return }
            tabManager.requestClose(tab, from: .closeButton)
        }
        cell.onMiddleClick = { [weak self, weak tab] in
            guard let self, let tab else { return }
            tabManager.requestClose(tab, from: .middleClick)
        }
    }

    private func tabsDidChange(_ motion: TabMotion?) {
        showActiveTab()
        let shown = dataSource.snapshot().itemIdentifiers
        guard shown != tabManager.tabs.map(\.id) else { return }
        UIView.updateTabList(motion) { self.showTabs(animated: $0) }
        // A new row can land past the end of the screen.
        if let active = tabManager.activeTabID, !shown.contains(active),
           let indexPath = dataSource.indexPath(for: active), window != nil
        {
            tableView.scrollToRow(at: indexPath, at: .none, animated: motion != nil)
        }
    }

    /// For a list about to come in, wherever it was left. A finger on it, or a scroll still running, keeps its place.
    func showActiveRow() {
        guard !tableView.isDragging, !tableView.isDecelerating, !tableView.hasActiveDrag, !tableView.hasActiveDrop,
              let active = tabManager.activeTabID, let indexPath = dataSource.indexPath(for: active)
        else { return }
        let shown = tableView.bounds.inset(by: tableView.adjustedContentInset)
        guard !shown.contains(tableView.rectForRow(at: indexPath)) else { return }
        tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
    }

    private func showTabs(animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        snapshot.appendSections([0])
        snapshot.appendItems(tabManager.tabs.map(\.id))
        // The footer depends on it.
        rowCount = tabManager.tabs.count
        dataSource.apply(snapshot, animatingDifferences: animated)
        placeNewTab()
    }

    /// In place: a reload would end a swipe or a drag under way.
    private func showActiveTab() {
        for case let cell as SidebarTabCell in tableView.visibleCells {
            guard let id = tableView.indexPath(for: cell).flatMap(dataSource.itemIdentifier(for:)) else { continue }
            cell.isActive = id == tabManager.activeTabID
        }
    }
}

// MARK: - Taps, swipes and menus

extension SidebarListView: UITableViewDelegate {
    func tableView(_: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        if let tab = tab(at: indexPath) {
            tabManager.activeTabID = tab.id
        }
    }

    func scrollViewDidScroll(_: UIScrollView) {
        placeNewTab()
    }

    // The section goes on above the first row and below the last. A tab held where there is no section would have its
    // gap closed again.

    func tableView(_: UITableView, viewForHeaderInSection _: Int) -> UIView? {
        filler()
    }

    func tableView(_: UITableView, heightForHeaderInSection _: Int) -> CGFloat {
        SidebarLayout.listHeaderHeight
    }

    func tableView(_: UITableView, viewForFooterInSection _: Int) -> UIView? {
        filler()
    }

    func tableView(_: UITableView, heightForFooterInSection _: Int) -> CGFloat {
        layout.listFooterHeight
    }

    private func filler() -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard SidebarTabCell.closesBySwipe, let tab = tab(at: indexPath) else { return nil }
        // Not `.destructive`, which takes the row out at once: closing may ask first, and be refused.
        let close = UIContextualAction(
            style: .normal,
            title: String(localized: "Close Tab"),
        ) { [weak self, weak tab] _, _, completion in
            completion(true)
            guard let self, let tab else { return }
            tabManager.requestClose(tab, from: .closeButton)
        }
        close.image = UIImage(systemName: "trash.fill")
        close.backgroundColor = .systemRed
        return UISwipeActionsConfiguration(actions: [close])
    }

    func tableView(
        _: UITableView,
        leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard SidebarTabCell.closesBySwipe, let attributes = tab(at: indexPath)?.attributes else { return nil }
        let lock = UIContextualAction(
            style: .normal,
            title: attributes.isLocked ? String(localized: "Unlock Tab") : String(localized: "Lock Tab"),
        ) { [weak attributes] _, _, completion in
            completion(true)
            attributes?.isLocked.toggle()
        }
        lock.image = UIImage(systemName: attributes.isLocked ? "lock.open.fill" : "lock.fill")
        lock.backgroundColor = tintColor
        return UISwipeActionsConfiguration(actions: [lock])
    }

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard !isAtDivider(point), let tab = tab(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(
            identifier: tab.id as NSUUID,
            previewProvider: nil,
        ) { [tabManager, interface] _ in
            TabMenu.menu(for: tab, in: tabManager, interface: interface)
        }
    }

    func tableView(
        _: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        menuPreview(for: configuration)
    }

    func tableView(
        _: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        menuPreview(for: configuration)
    }

    /// A finger may rest there before it drags the line. Lifting the row, or its menu, would take the drag from it.
    private func isAtDivider(_ point: CGPoint) -> Bool {
        let distance = effectiveUserInterfaceLayoutDirection == .rightToLeft ? point.x : tableView.bounds.width - point.x
        return SidebarDividerRules.accepts(distance: -distance, isBesideTabStrip: false)
    }

    private func menuPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let id = configuration.identifier as? UUID,
              let indexPath = dataSource.indexPath(for: id),
              let cell = tableView.cellForRow(at: indexPath) as? SidebarTabCell, cell.window != nil
        else { return nil }
        return UITargetedPreview(view: cell, parameters: cell.previewParameters())
    }
}

// MARK: - Dragging tabs

extension SidebarListView: UITableViewDragDelegate, UITableViewDropDelegate {
    func tableView(
        _: UITableView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath,
    ) -> [UIDragItem] {
        guard !isAtDivider(session.location(in: tableView)) else { return [] }
        return tab(at: indexPath).map { [TabDragItem.item(for: $0, in: tabManager)] } ?? []
    }

    func tableView(_: UITableView, dragPreviewParametersForRowAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        previewParameters(at: indexPath)
    }

    func tableView(_: UITableView, dropPreviewParametersForRowAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        previewParameters(at: indexPath)
    }

    private func previewParameters(at indexPath: IndexPath) -> UIDragPreviewParameters? {
        (tableView.cellForRow(at: indexPath) as? SidebarTabCell)?.previewParameters()
    }

    func tableView(_: UITableView, canHandle session: UIDropSession) -> Bool {
        TabListDrop.canHandle(session)
    }

    func tableView(_: UITableView, dropSessionDidEnter session: UIDropSession) {
        dropSession = session
        // Lets a tab dragged over New Tab reach the end of the list behind it.
        newTabBar.isUserInteractionEnabled = false
    }

    func tableView(
        _: UITableView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath _: IndexPath?,
    ) -> UITableViewDropProposal {
        let resting = tableView.indexPathForRow(at: session.location(in: tableView)).flatMap(tab(at:))
        let outcome = tabDrop.update(session, over: resting)
        makesRoomForTab = outcome == .join
        guard outcome != nil else { return UITableViewDropProposal(operation: .cancel) }
        return UITableViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    /// The gap opens, and the tab lands, in the row under the finger. The system would wait for the row's middle.
    func tableView(
        _: UITableView,
        targetIndexPathForMoveFromRowAt _: IndexPath,
        toProposedIndexPath proposed: IndexPath,
    ) -> IndexPath {
        guard let dropSession else { return proposed }
        let row = SidebarLayout.row(
            at: dropSession.location(in: tableView).y,
            rowHeight: tableView.rowHeight,
            count: rowCount,
        )
        return IndexPath(row: row, section: proposed.section)
    }

    func tableView(_: UITableView, dropSessionDidExit _: UIDropSession) {
        endDrop()
    }

    func tableView(_: UITableView, dropSessionDidEnd _: UIDropSession) {
        endDrop()
    }

    private func endDrop() {
        tabDrop.end()
        dropSession = nil
        setNeedsLayout()
        makesRoomForTab = false
        newTabBar.isUserInteractionEnabled = true
    }

    func tableView(_: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        makesRoomForTab = false
        let neighbor = tabDrop.neighbor(at: coordinator.destinationIndexPath?.row)
        guard let tab = TabDragItem.drop(coordinator.session, in: tabManager, inSlotOf: neighbor),
              let indexPath = dataSource.indexPath(for: tab.id),
              let item = coordinator.items.first?.dragItem
        else { return }
        coordinator.drop(item, toRowAt: indexPath)
    }
}
