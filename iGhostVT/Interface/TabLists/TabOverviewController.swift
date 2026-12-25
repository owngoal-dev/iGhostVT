//
//  TabOverviewController.swift
//  iGhostVT
//

import Combine
import UIKit

/// Every tab of a window as a card, over the whole window.
final class TabOverviewController: UIViewController {
    var onAppear: (() -> Void)?
    var onDisappear: (() -> Void)?

    private enum Item: Hashable {
        case tab(UUID)
        case newTab
    }

    /// 160 fits two cards on a 375 pt phone.
    private static let cardWidth: ClosedRange<CGFloat> = 160 ... 280
    private static let columnSpacing: CGFloat = 14
    /// Between the title and the cards' own margin.
    private static let titleSpacing: CGFloat = 32 / 3
    private static let newTabHeight: CGFloat = 190

    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let onClose: () -> Void

    private let layout = CardLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private lazy var dataSource = makeDataSource()
    private let bar = OverviewBar()
    private let closeAll = GlassView(shape: .capsule, isInteractive: true)
    private lazy var barBottom = bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
    private weak var heading: OverviewHeading?
    private lazy var tabDrop = TabListDrop(tabManager: tabManager)
    private var cardSize = CGSize(width: cardWidth.lowerBound, height: TabCardCell.height)
    private var observations: Set<AnyCancellable> = []

    init(tabManager: TabManager, interface: WindowInterfaceState, onClose: @escaping () -> Void) {
        self.tabManager = tabManager
        self.interface = interface
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .coverVertical
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    #if !targetEnvironment(macCatalyst)
        /// As in the window under it. A full-screen page has its own say, and the status bar would turn on its way.
        @available(iOS 27.1, *)
        override var preferredVerticalBarBehavior: UIVerticalBarBehavior {
            .disabled
        }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        buildCollection()
        buildBar()
        showTheme()
        showTabs(animated: false)
        tabManager.didChange.sink { [weak self] in self?.tabsDidChange($0) }.store(in: &observations)
        AppTheme.shared.didChange.sink { [weak self] in self?.showTheme() }.store(in: &observations)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onAppear?()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onDisappear?()
    }

    // MARK: - Parts

    private func buildCollection() {
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.contentInsetAdjustmentBehavior = .always
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        // Off by default on a phone.
        collectionView.dragInteractionEnabled = true
        collectionView.allowsFocus = false
        layout.minimumInteritemSpacing = Self.columnSpacing
        layout.minimumLineSpacing = DS.Padding.m
        view.fill(with: collectionView)
    }

    private func buildBar() {
        let settings = BarButton(symbol: "gearshape", label: String(localized: "Settings"))
        settings.addAction(
            // The window opens it over the overview: closing that first would set two transitions against each other.
            UIAction { [weak interface] _ in interface?.showsSettingsSheet = true },
            for: .primaryActionTriggered,
        )
        closeAll.contentView.fill(with: Self.textButton(
            String(localized: "Close All"),
            .control,
            color: .systemRed,
        ) { [weak self] in
            self?.requestCloseAll()
        })
        let done = GlassView(shape: .capsule, isInteractive: true)
        done.contentView.fill(with: Self.textButton(
            String(localized: "Done"),
            .controlEmphasis,
            color: .label,
        ) { [weak self] in
            self?.onClose()
        })
        bar.install([settings, closeAll, done])
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor, constant: DS.Padding.l),
            bar.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor, constant: -DS.Padding.l),
            barBottom,
        ])
    }

    private static func textButton(
        _ title: String,
        _ role: DS.TextRole,
        color: UIColor,
        action: @escaping () -> Void,
    ) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.baseForegroundColor = color
        configuration.contentInsets = NSDirectionalEdgeInsets(
            top: 0,
            leading: DS.Padding.l,
            bottom: 0,
            trailing: DS.Padding.l,
        )
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var attributes = $0
            attributes.font = DS.font(role)
            return attributes
        }
        let button = TextSizedButton(configuration: configuration)
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        button.heightAnchor.constraint(equalToConstant: OverviewBar.height).isActive = true
        return button
    }

    private func makeDataSource() -> UICollectionViewDiffableDataSource<Int, Item> {
        let card = UICollectionView.CellRegistration<TabCardCell, UUID> { [weak self] cell, _, id in
            guard let self, let tab = tab(id) else { return }
            configure(cell, for: tab)
        }
        let newTab = UICollectionView.CellRegistration<NewTabCardCell, Item> { [weak self] cell, _, _ in
            guard let self else { return }
            cell.attach(to: tabManager, onOpen: onClose)
        }
        let heading = UICollectionView.SupplementaryRegistration<OverviewHeading>(
            elementKind: UICollectionView.elementKindSectionHeader,
        ) { [weak self] heading, _, _ in
            guard let self else { return }
            heading.text = headingText
            heading.followThemeLook(traitCollection)
            self.heading = heading
        }
        let dataSource = UICollectionViewDiffableDataSource<Int, Item>(
            collectionView: collectionView,
        ) { collectionView, indexPath, item in
            switch item {
            case let .tab(id):
                collectionView.dequeueConfiguredReusableCell(using: card, for: indexPath, item: id)
            case .newTab:
                collectionView.dequeueConfiguredReusableCell(using: newTab, for: indexPath, item: item)
            }
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: heading, for: indexPath)
        }
        return dataSource
    }

    private func showTheme() {
        view.backgroundColor = AppTheme.shared.backgroundColor
        bar.followThemeLook(traitCollection)
        heading?.followThemeLook(traitCollection)
        for cell in collectionView.visibleCells {
            (cell as? TabCardCell)?.showTheme()
            (cell as? NewTabCardCell)?.showTheme()
        }
    }

    // MARK: - Layout

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safeArea = view.safeAreaInsets
        let margin = max(DS.Padding.s, DS.Padding.l - safeArea.bottom)
        barBottom.constant = -margin
        let covered = DS.Padding.s + OverviewBar.height + margin
        if collectionView.contentInset.bottom != covered {
            collectionView.contentInset.bottom = covered
            collectionView.verticalScrollIndicatorInsets.bottom = covered
        }

        let scale = max(1, traitCollection.displayScale)
        let width = view.bounds.width - safeArea.left - safeArea.right
        let columns = OverviewGrid.columns(
            width: width - 2 * DS.Padding.l,
            minimum: Self.cardWidth.lowerBound,
            maximum: Self.cardWidth.upperBound,
            spacing: Self.columnSpacing,
        )
        let size = CGSize(
            width: (columns.width * scale).rounded(.down) / scale,
            height: (TabCardCell.height * scale).rounded(.up) / scale,
        )
        let grid = CGFloat(columns.count) * size.width + CGFloat(columns.count - 1) * Self.columnSpacing
        // Rounded down, so the cards never miss their column by a fraction of a pixel.
        let side = max(0, ((width - grid) / 2 * scale).rounded(.down) / scale)
        let insets = UIEdgeInsets(top: DS.Padding.l, left: side, bottom: DS.Padding.l, right: side)
        let headingHeight = DS.Padding.m + DS.font(.title).lineHeight.rounded(.up) + Self.titleSpacing
        guard size != cardSize || insets != layout.sectionInset || headingHeight != layout.headerReferenceSize.height
        else { return }
        cardSize = size
        layout.sectionInset = insets
        layout.headerReferenceSize = CGSize(width: width, height: headingHeight)
        layout.invalidateLayout()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) {
            showTheme()
        }
        if traitCollection.preferredContentSizeCategory != previous?.preferredContentSizeCategory {
            view.setNeedsLayout()
        }
    }

    // MARK: - Tabs

    private func tab(_ id: UUID) -> TerminalTab? {
        tabManager.tabs.first { $0.id == id }
    }

    private func tab(at indexPath: IndexPath) -> TerminalTab? {
        guard case let .tab(id) = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return tab(id)
    }

    private func configure(_ cell: TabCardCell, for tab: TerminalTab) {
        cell.show(tab, isActive: tab.id == tabManager.activeTabID)
        cell.onSelect = { [weak self, weak tab] in
            guard let self, let tab else { return }
            select(tab)
        }
        cell.onClose = { [weak self, weak tab] in
            guard let self, let tab else { return }
            tabManager.requestClose(tab, from: .closeButton)
        }
    }

    private func select(_ tab: TerminalTab) {
        tabManager.activeTabID = tab.id
        onClose()
    }

    private var items: [Item] {
        tabManager.tabs.map { .tab($0.id) } + [.newTab]
    }

    private var headingText: String {
        tabManager.tabs.isEmpty ? String(localized: "No Tabs") : tabManager.tabCountText
    }

    private func tabsDidChange(_ motion: TabMotion?) {
        for case let cell as TabCardCell in collectionView.visibleCells {
            guard let indexPath = collectionView.indexPath(for: cell),
                  case let .tab(id) = dataSource.itemIdentifier(for: indexPath)
            else { continue }
            cell.isActive = id == tabManager.activeTabID
        }
        guard dataSource.snapshot().itemIdentifiers != items else { return }
        UIView.updateTabList(motion) { self.showTabs(animated: $0) }
    }

    private func showTabs(animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
        snapshot.appendSections([0])
        snapshot.appendItems(items)
        dataSource.apply(snapshot, animatingDifferences: animated)
        heading?.text = headingText
        closeAll.isHidden = tabManager.tabs.isEmpty
        bar.layoutIfNeeded()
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
                AlertAction("Close All", role: .destructive, isDefault: true) { [tabManager] in
                    tabManager.closeAll()
                },
            ],
        ).present(in: view.window)
    }
}

// MARK: - Taps and menus

extension TabOverviewController: UICollectionViewDelegateFlowLayout {
    func collectionView(
        _: UICollectionView,
        layout _: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath,
    ) -> CGSize {
        if case .newTab = dataSource.itemIdentifier(for: indexPath) {
            return CGSize(width: cardSize.width, height: Self.newTabHeight)
        }
        return cardSize
    }

    func collectionView(_: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        tab(at: indexPath) != nil
    }

    func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        if let tab = tab(at: indexPath) {
            select(tab)
        }
    }

    @available(iOS 16.0, *)
    func collectionView(
        _: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        indexPaths.first.flatMap(menu(at:))
    }

    @available(iOS 16.0, *)
    func collectionView(
        _: UICollectionView,
        contextMenuConfiguration _: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath,
    ) -> UITargetedPreview? {
        menuPreview(at: indexPath)
    }

    @available(iOS 16.0, *)
    func collectionView(
        _: UICollectionView,
        contextMenuConfiguration _: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath,
    ) -> UITargetedPreview? {
        menuPreview(at: indexPath)
    }

    /// iOS 15.
    func collectionView(
        _: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        menu(at: indexPath)
    }

    /// iOS 15.
    func collectionView(
        _: UICollectionView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        menuPreview(for: configuration)
    }

    /// iOS 15.
    func collectionView(
        _: UICollectionView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        menuPreview(for: configuration)
    }

    private func menuPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        (configuration.identifier as? UUID).flatMap { dataSource.indexPath(for: .tab($0)) }.flatMap(menuPreview(at:))
    }

    private func menu(at indexPath: IndexPath) -> UIContextMenuConfiguration? {
        guard let tab = tab(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(
            identifier: tab.id as NSUUID,
            previewProvider: nil,
        ) { [tabManager, interface] _ in
            TabMenu.menu(for: tab, in: tabManager, interface: interface)
        }
    }

    private func menuPreview(at indexPath: IndexPath) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) as? TabCardCell, cell.window != nil
        else { return nil }
        return UITargetedPreview(view: cell, parameters: cell.previewParameters())
    }
}

// MARK: - Dragging tabs

extension TabOverviewController: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(
        _: UICollectionView,
        itemsForBeginning _: UIDragSession,
        at indexPath: IndexPath,
    ) -> [UIDragItem] {
        tab(at: indexPath).map { [TabDragItem.item(for: $0, in: tabManager)] } ?? []
    }

    func collectionView(
        _: UICollectionView,
        dragPreviewParametersForItemAt indexPath: IndexPath,
    ) -> UIDragPreviewParameters? {
        (collectionView.cellForItem(at: indexPath) as? TabCardCell)?.previewParameters()
    }

    func collectionView(
        _: UICollectionView,
        dropPreviewParametersForItemAt indexPath: IndexPath,
    ) -> UIDragPreviewParameters? {
        (collectionView.cellForItem(at: indexPath) as? TabCardCell)?.previewParameters()
    }

    func collectionView(_: UICollectionView, canHandle session: UIDropSession) -> Bool {
        TabListDrop.canHandle(session)
    }

    func collectionView(
        _: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destination: IndexPath?,
    ) -> UICollectionViewDropProposal {
        let resting = collectionView.indexPathForItem(at: session.location(in: collectionView)).flatMap(tab(at:))
        guard let outcome = tabDrop.update(session, over: resting) else {
            return UICollectionViewDropProposal(operation: .cancel)
        }
        // The new-tab card stays last, so there is no gap to open where it is. Between the cards the last one stays open.
        let last = tabManager.tabs.count - (outcome == .reorder ? 1 : 0)
        if let destination, destination.item > last {
            return UICollectionViewDropProposal(operation: .move, intent: .unspecified)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_: UICollectionView, dropSessionDidEnter _: UIDropSession) {
        // Lets a tab go over the bar's buttons too, to the cards behind them.
        bar.isUserInteractionEnabled = false
    }

    func collectionView(_: UICollectionView, dropSessionDidExit _: UIDropSession) {
        endDrop()
    }

    func collectionView(_: UICollectionView, dropSessionDidEnd _: UIDropSession) {
        endDrop()
    }

    private func endDrop() {
        tabDrop.end()
        bar.isUserInteractionEnabled = true
    }

    func collectionView(_: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        let neighbor = tabDrop.neighbor(at: coordinator.destinationIndexPath?.item)
        guard let tab = TabDragItem.drop(coordinator.session, in: tabManager, inSlotOf: neighbor),
              let indexPath = dataSource.indexPath(for: .tab(tab.id)),
              let item = coordinator.items.first?.dragItem
        else { return }
        coordinator.drop(item, toItemAt: indexPath)
    }
}

/// Mirrors in right-to-left languages, which the system's own does not.
private final class CardLayout: UICollectionViewFlowLayout {
    override var flipsHorizontallyInOppositeLayoutDirection: Bool {
        true
    }
}

private final class OverviewHeading: UICollectionReusableView {
    private let label = StyledLabel(.title)

    var text: String? {
        get { label.text }
        set { label.text = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .center
        label.accessibilityTraits = .header
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: DS.Padding.m),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// The dashed card after the last tab.
private final class NewTabCardCell: UICollectionViewCell {
    private let button = TextSizedButton(type: .custom)
    private let outline = CAShapeLayer()
    private var isAttached = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        outline.fillColor = nil
        outline.lineWidth = 1
        outline.lineDashPattern = [6, 4]
        layer.addSublayer(outline)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "plus")
        configuration.baseForegroundColor = .secondaryLabel
        button.configuration = configuration
        button.configurationUpdateHandler = { button in
            button.configuration?.preferredSymbolConfigurationForImage = DS.symbolConfiguration(.symbol)
        }
        button.accessibilityLabel = String(localized: "New Tab")
        contentView.fill(with: button)
        showTheme()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Once: the cell comes back here every time it scrolls into view.
    func attach(to tabManager: TabManager, onOpen: @escaping () -> Void) {
        guard !isAttached else { return }
        isAttached = true
        NewTabControl.attach(to: button, tabManager: tabManager, onOpen: onOpen)
    }

    func showTheme() {
        button.followThemeLook(traitCollection)
        outline.strokeColor = AppTheme.shared.hairlineColor.resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        outline.frame = bounds
        outline.path = UIBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            cornerRadius: TabCardCell.cornerRadius - 0.5,
        ).cgPath
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) {
            showTheme()
        }
    }
}

/// Settings, Close All and Done with even gaps between them; the cards scroll and take touches in the gaps.
private final class OverviewBar: UIView {
    static let height: CGFloat = 44

    private let glass = GlassGroupView(spacing: DS.Padding.m)
    private let row = UIStackView()

    func install(_ controls: [UIView]) {
        for control in controls {
            row.addArrangedSubview(control)
        }
        row.distribution = .equalSpacing
        row.spacing = DS.Padding.s
        glass.contentView.fill(with: row)
        fill(with: glass)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        row.arrangedSubviews.contains { !$0.isHidden && $0.point(inside: convert(point, to: $0), with: event) }
    }
}
