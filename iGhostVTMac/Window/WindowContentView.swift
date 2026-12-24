//
//  WindowContentView.swift
//  iGhostVT
//

import AppKit
import Combine

/// Everything in a terminal window: the sidebar, and beside it the tab strip over the terminals. The only one who sets
/// their frames.
final class WindowContentView: NSView {
    private static let windowButtonsEnd: CGFloat = 70

    /// What the tab overview slides over.
    let stage = StageView()

    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let sidebar: SidebarListView
    private let strip: TabStripView
    private let panes: PaneHostView
    private let findDock = FindDockView()
    private let divider: SidebarDivider
    private let slide = ViewSlide()
    private var sidebarState: SidebarState
    private var draggedWidth: Double?
    private var subscriptions: Set<AnyCancellable> = []

    init(tabManager: TabManager, interface: WindowInterfaceState, focus: FocusKeeper) {
        self.tabManager = tabManager
        self.interface = interface
        sidebarState = interface.sidebar
        sidebar = SidebarListView(tabManager: tabManager, interface: interface)
        strip = TabStripView(tabManager: tabManager, interface: interface)
        panes = PaneHostView(tabManager: tabManager, focus: focus)
        divider = SidebarDivider(interface: interface)
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(stage)
        for view in [panes, strip, findDock, sidebar, divider] as [NSView] {
            view.wantsLayer = true
            stage.addSubview(view)
        }
        stage.onResize = { [weak self] in self?.place() }
        divider.onDrag = { [weak self] width in
            self?.draggedWidth = width
            self?.slide.finish()
            self?.place()
        }
        findDock.search = tabManager.activeTab?.search
        strip.leadingInset = sidebarState.showsSidebar ? 0 : Self.windowButtonsEnd
        hideSidebarIfClosed()
        registerForDraggedTypes([Self.tabType])

        tabManager.didChange.sink { [weak self] _ in
            self?.findDock.search = self?.tabManager.activeTab?.search
        }.store(in: &subscriptions)
        interface.$sidebar.dropFirst().sink { [weak self] state in
            self?.sidebarDidChange(to: state)
        }.store(in: &subscriptions)
        AppTheme.shared.didChange.sink { [weak self] in
            self?.needsDisplay = true
            self?.divider.needsDisplay = true
        }.store(in: &subscriptions)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool {
        true
    }

    // MARK: - Background

    override var wantsUpdateLayer: Bool {
        true
    }

    /// Once for the whole window: what lies on top draws none, or a translucent window would be darker there.
    override func updateLayer() {
        layer?.backgroundColor = AppTheme.shared.backgroundColor
            .withAlphaComponent(WindowTranslucency.opacity).cgColor
    }

    // MARK: - Layout

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        stage.frame = bounds
        // The overview, or an alert, over it.
        for view in subviews where view !== stage {
            view.resize(withOldSuperviewSize: oldSize)
        }
    }

    private func place() {
        let layout = WindowLayout(
            size: stage.bounds.size,
            stripHeight: TabStripView.height,
            findHeight: FindDockView.height,
            sidebarWidth: draggedWidth ?? WindowInterfaceState.shownWidth(of: sidebarState),
            showsSidebar: sidebarState.showsSidebar,
            isRightToLeft: isMirrored,
        )
        sidebar.frame = layout.sidebar
        divider.place(at: layout.sidebarEdge, height: layout.sidebar.height)
        panes.frame = layout.panes
        strip.frame = layout.strip
        findDock.frame = layout.findDock
    }

    private var isMirrored: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    // MARK: - Sidebar

    private func sidebarDidChange(to state: SidebarState) {
        let previous = sidebarState
        sidebarState = state
        if state.showsSidebar != previous.showsSidebar {
            slideSidebar(shown: state.showsSidebar)
        } else if state.sidebarWidth != previous.sidebarWidth {
            slide.finish()
            place()
        }
    }

    /// The terminals take their new size once, at the start, and only their picture slides with the sidebar. The bar
    /// and the find field keep both their ends in view, so they stretch.
    private func slideSidebar(shown: Bool) {
        slide.finish()
        let bars = [strip.frame, findDock.frame]
        sidebar.isHidden = false
        divider.isHidden = false
        place()
        let targets = [strip.frame, findDock.frame]
        (strip.frame, findDock.frame) = (bars[0], bars[1])
        DS.animate(.smooth) {
            (self.strip.frame, self.findDock.frame) = (targets[0], targets[1])
            self.strip.leadingInset = shown ? 0 : Self.windowButtonsEnd
            self.strip.layoutSubtreeIfNeeded()
            self.findDock.layoutSubtreeIfNeeded()
        }
        let width = sidebar.frame.width
        let away = CGSize(width: isMirrored ? width : -width, height: 0)
        let back = CGSize(width: -away.width, height: 0)
        let moves: [ViewSlide.Move] = shown
            ? [sidebar, divider, panes].map { .init(view: $0, from: away) }
            : [.init(view: sidebar, to: away), .init(view: divider, to: away), .init(view: panes, from: back)]
        slide.run(moves) { [weak self] in
            self?.hideSidebarIfClosed()
        }
    }

    private func hideSidebarIfClosed() {
        sidebar.isHidden = !sidebarState.showsSidebar
        divider.isHidden = !sidebarState.showsSidebar
        window?.invalidateCursorRects(for: divider)
    }

    // MARK: - Tabs from other windows

    private static let tabType = NSPasteboard.PasteboardType(TabItemType.type.identifier)

    private func source(of info: any NSDraggingInfo) -> TabWindowMove.Source? {
        let id = info.draggingPasteboard.string(forType: Self.tabType).flatMap(UUID.init(uuidString:))
        guard let source = id.flatMap(TabWindowMove.source(ofTab:)) else { return nil }
        let drop = TabDrop(
            from: source.window,
            to: tabManager,
            canChangeWindows: TabWindowMove.canMerge(source.tab),
        )
        return drop == .join ? source : nil
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        source(of: sender) == nil ? [] : .move
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    /// Let go anywhere that is not a tab, it goes last.
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let source = source(of: sender) else { return false }
        TabWindowMove.merge(source, into: tabManager)
        return true
    }
}

final class StageView: NSView {
    var onResize: () -> Void = {}

    override var isFlipped: Bool {
        true
    }

    override func resizeSubviews(withOldSize _: NSSize) {
        onResize()
    }
}
