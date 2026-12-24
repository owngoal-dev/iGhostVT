//
//  NewTabPickerController.swift
//  iGhostVT
//

import AppKit
import Combine

/// What a new tab can open, with a field to search it. It fills in while it is open, so a device that answers late
/// still shows up.
final class NewTabPickerController: NSViewController {
    private static let scopeWidth: CGFloat = 185
    private static let resultWidth: CGFloat = 323
    private static let searchHeight: CGFloat = 34
    private static let listHeights: ClosedRange<CGFloat> = 92 ... 308
    private static let dividerWidth: CGFloat = 1

    private let tabManager: TabManager
    /// Closes the popover before anything opens.
    private let dismiss: () -> Void
    private let onOpen: () -> Void
    private var chosenScope: NewTabPickerContent.Scope
    private var highlightedID: String?

    private let field = QueryTextField(placeholder: String(
        localized: "Search",
        comment: "Placeholder of the search field over the Mac's new-tab popover",
    ))
    private let magnifier = GlyphView("magnifyingglass", role: .body, color: .secondaryLabelColor)
    private let scopeList = PickerListView(scrollerMargin: 0)
    private let resultList = PickerListView(scrollerMargin: DS.Padding.s)
    private let scopeScroll = NSScrollView()
    private let resultScroll = NSScrollView()
    private let searchDivider = PlateView(radius: 0, fill: .separatorColor)
    private let columnDivider = PlateView(radius: 0, fill: .separatorColor)
    private var observations: Set<AnyCancellable> = []

    private var scopes: [NewTabPickerContent.ScopeItem] = []
    private var rows: [NewTabPickerContent.Row] = []

    init(
        tabManager: TabManager,
        scope: NewTabPickerContent.Scope,
        dismiss: @escaping () -> Void,
        onOpen: @escaping () -> Void,
    ) {
        self.tabManager = tabManager
        self.dismiss = dismiss
        self.onOpen = onOpen
        chosenScope = scope
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = PickerRootView()
        root.onLayout = { [weak self] in self?.layOut(in: $0) }
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        for (scroll, list) in [(scopeScroll, scopeList), (resultScroll, resultList)] {
            scroll.documentView = list
            scroll.drawsBackground = false
            scroll.automaticallyAdjustsContentInsets = false
        }
        // A scroller that is always there would cover the counts.
        scopeScroll.hasVerticalScroller = false
        resultScroll.hasVerticalScroller = true
        resultScroll.autohidesScrollers = true
        for part in [magnifier, field, searchDivider, scopeScroll, columnDivider, resultScroll] {
            view.addSubview(part)
        }

        field.onEdit = { [weak self] _ in self?.refresh() }
        field.onCommand = { [weak self] in self?.perform($0) ?? false }
        scopeList.onPick = { [weak self] id in
            guard let self, let item = scopes.first(where: { Self.id(of: $0.scope) == id }) else { return }
            choose(item.scope)
        }
        resultList.onPick = { [weak self] id in
            self?.rows.first { $0.id == id }.map { self?.open($0) }
        }
        resultList.onHover = { [weak self] id in
            guard let self, id != highlighted?.id else { return }
            highlightedID = id
            refresh()
        }
        refresh()

        // Each of these announces a change before making it.
        Publishers.MergeMany([
            tabManager.didChange.map { _ in () }.eraseToAnyPublisher(),
            RecentDirectoryStore.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            RemoteHostDirectory.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            RemoteSessionCatalog.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
        ])
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.refresh() }
        .store(in: &observations)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeKey()
        field.focus()
    }

    // MARK: - Content

    /// The highlighted row, or the first one while none is.
    private var highlighted: NewTabPickerContent.Row? {
        rows.first { $0.id == highlightedID } ?? rows.first
    }

    private var scope: NewTabPickerContent.Scope {
        scopes.contains { $0.scope == chosenScope } ? chosenScope : .all
    }

    private func refresh() {
        let content = NewTabPickerContent(
            choices: NewTabDirectoryChoices(tabManager: tabManager),
            tabManager: tabManager,
        )
        scopes = content.scopes
        let pane = content.pane(for: scope, query: field.stringValue)
        rows = pane.sections.flatMap(\.rows).filter(\.isEnabled)
        let scopeItems = Self.items(for: scopes), results = Self.items(for: pane)
        scopeList.show(scopeItems, highlighted: Self.id(of: scope))
        resultList.show(results, highlighted: highlighted?.id)
        scopeList.setFrameSize(NSSize(width: Self.scopeWidth, height: PickerListView.height(of: scopeItems)))
        resultList.setFrameSize(NSSize(width: Self.resultWidth, height: PickerListView.height(of: results)))

        // By everything there is, not by what is showing: typing or another scope never resizes the popover.
        let resting = PickerListView.height(of: Self.items(for: content.pane(for: .all, query: "")))
        let column = scopes.count > 1 ? PickerListView.height(of: scopeItems) : 0
        let height = min(max(resting, column, Self.listHeights.lowerBound), Self.listHeights.upperBound)
        let size = NSSize(
            width: Self.resultWidth + (scopes.count > 1 ? Self.scopeWidth + Self.dividerWidth : 0),
            height: Self.searchHeight + Self.dividerWidth + ceil(height),
        )
        if preferredContentSize != size {
            preferredContentSize = size
        }
        view.needsLayout = true
    }

    private static func id(of scope: NewTabPickerContent.Scope) -> String {
        switch scope {
        case .all: "all"
        case .local: "local"
        case let .host(id): "host:" + id
        }
    }

    private static func items(for scopes: [NewTabPickerContent.ScopeItem]) -> [PickerItem] {
        scopes.flatMap { scope -> [PickerItem] in
            let item = PickerItem(
                id: id(of: scope.scope),
                kind: .choice,
                title: scope.title,
                symbol: scope.symbol,
                detail: scope.count.map(String.init) ?? "",
                detailIsCount: true,
                isQuiet: !scope.isAvailable,
                emphasizesHighlight: true,
                spokenDetail: scope.status,
            )
            guard scope.startsDevices else { return [item] }
            return [PickerItem(id: "devices", kind: .header, title: String(localized: "Other Devices")), item]
        }
    }

    private static func items(for pane: NewTabPickerContent.Pane) -> [PickerItem] {
        var items = pane.sections.flatMap { section -> [PickerItem] in
            let header = section.title.map { [PickerItem(id: "header:" + section.id, kind: .header, title: $0)] } ?? []
            return header + section.rows.map { row in
                PickerItem(
                    id: row.id,
                    kind: .choice,
                    title: row.title,
                    symbol: row.symbol,
                    detail: row.detail ?? "",
                    isChecked: row.isOpenHere,
                    isEnabled: row.isEnabled,
                )
            }
        }
        if let note = pane.note {
            items.append(PickerItem(id: "note", kind: .note(isAlone: pane.sections.isEmpty), title: note))
        }
        return items
    }

    // MARK: - Keyboard

    private func perform(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveUp): move(by: -1)
        case #selector(NSResponder.moveDown): move(by: 1)
        case #selector(NSResponder.insertTab): cycleScope(by: 1)
        case #selector(NSResponder.insertBacktab): cycleScope(by: -1)
        case #selector(NSResponder.insertNewline): highlighted.map(open)
        case #selector(NSResponder.cancelOperation): dismiss()
        default: return false
        }
        return true
    }

    private func move(by step: Int) {
        guard let current = highlighted, let index = rows.firstIndex(where: { $0.id == current.id }) else { return }
        let next = rows[min(max(index + step, 0), rows.count - 1)].id
        highlightedID = next
        refresh()
        resultList.scrollToLine(next)
    }

    private func cycleScope(by step: Int) {
        guard scopes.count > 1, let index = scopes.firstIndex(where: { $0.scope == scope }) else { return }
        let next = scopes[(index + step + scopes.count) % scopes.count].scope
        choose(next)
        scopeList.scrollToLine(Self.id(of: next))
    }

    private func choose(_ scope: NewTabPickerContent.Scope) {
        chosenScope = scope
        highlightedID = nil
        refresh()
        resultList.scroll(.zero)
    }

    private func open(_ row: NewTabPickerContent.Row) {
        dismiss()
        switch row.action {
        case let .open(origin):
            tabManager.newTab(origin)
        case let .attach(hostID, sessionIDs):
            for sessionID in sessionIDs {
                tabManager.openRemoteTab(attachingTo: sessionID, hostID: hostID)
            }
        }
        onOpen()
    }

    // MARK: - Layout

    private func layOut(in root: NSView) {
        let width = root.bounds.width, search = Self.searchHeight
        let symbol = magnifier.intrinsicContentSize
        root.place(magnifier, leading: DS.Padding.l, y: 0, width: symbol.width, height: search)
        let start = DS.Padding.l + symbol.width + DS.Padding.s
        let fieldHeight = field.intrinsicContentSize.height
        root.place(
            field,
            leading: start,
            y: (search - fieldHeight) / 2,
            width: width - start - DS.Padding.l,
            height: fieldHeight,
        )
        root.place(searchDivider, leading: 0, y: search, width: width, height: Self.dividerWidth)

        let top = search + Self.dividerWidth
        let height = root.bounds.height - top
        let hasScopes = scopes.count > 1
        scopeScroll.isHidden = !hasScopes
        columnDivider.isHidden = !hasScopes
        root.place(scopeScroll, leading: 0, y: top, width: Self.scopeWidth, height: height)
        root.place(columnDivider, leading: Self.scopeWidth, y: top, width: Self.dividerWidth, height: height)
        let results = hasScopes ? Self.scopeWidth + Self.dividerWidth : 0
        root.place(resultScroll, leading: results, y: top, width: width - results, height: height)
    }
}

private final class PickerRootView: FlippedView {
    var onLayout: (NSView) -> Void = { _ in }

    override func layout() {
        super.layout()
        onLayout(self)
    }
}
