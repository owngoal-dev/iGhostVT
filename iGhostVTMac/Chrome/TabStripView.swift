//
//  TabStripView.swift
//  iGhostVT
//

import AppKit
import Combine

/// The bar on top of the terminal column: chips while the sidebar is closed, the active tab's title while it is open.
final class TabStripView: WindowDragView {
    static let height: CGFloat = 43
    /// Where the pointer holds a window that a chip was just pulled out into: on its first chip.
    static let firstChipGrip = CGSize(width: 159, height: 21.5)
    private static let controlSize: CGFloat = 31

    /// Room for the window's own buttons, which the sidebar makes while it is open.
    var leadingInset: CGFloat = 0 {
        didSet {
            if leadingInset != oldValue { needsLayout = true }
        }
    }

    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let sidebarButton = GlassView(shape: .capsule)
    private let newTabButton = GlassView(shape: .capsule)
    private let moreButton = GlassView(shape: .capsule)
    /// The same piece of glass whether the sidebar is open or not; only what is inside it changes.
    private let capsule = GlassView(shape: .capsule)
    private let capsuleContent: StripCapsuleContent
    private var showsSidebar: Bool
    private var observations: Set<AnyCancellable> = []

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        showsSidebar = interface.showsSidebar
        capsuleContent = StripCapsuleContent(tabManager: tabManager, interface: interface)
        super.init(frame: .zero)
        wantsLayer = true

        capsule.contentView = capsuleContent
        sidebarButton.contentView = button(
            "sidebar.leading",
            label: String(localized: "Toggle Sidebar"),
            action: #selector(toggleSidebar),
        )
        newTabButton.contentView = button("plus", label: String(localized: "New Tab"), action: #selector(newTab(_:)))
        let more = button("ellipsis", label: String(localized: "Tab Menu"), action: #selector(showMenu(_:)))
        more.sendAction(on: .leftMouseDown)
        moreButton.contentView = more
        for view in [capsule, sidebarButton, newTabButton, moreButton] {
            addSubview(view)
        }

        tabManager.didChange.sink { [weak self] motion in
            self?.tabsDidChange(motion)
        }.store(in: &observations)
        interface.$sidebar.map(\.showsSidebar).removeDuplicates().sink { [weak self] shows in
            self?.sidebarDidChange(shows)
        }.store(in: &observations)
        showContent(animated: false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func button(_ symbol: String, label: String, action: Selector) -> BarButton {
        let button = BarButton(symbol: symbol, label: label, side: Self.controlSize)
        button.target = self
        button.action = action
        button.refusesFirstResponder = true
        return button
    }

    // MARK: - State

    private func tabsDidChange(_ motion: TabMotion?) {
        capsuleContent.update(motion)
        showContent(animated: motion != nil)
    }

    private func sidebarDidChange(_ shows: Bool) {
        guard shows != showsSidebar else { return }
        showsSidebar = shows
        showContent(animated: true)
        guard window != nil else { return needsLayout = true }
        DS.animate(.smooth) {
            self.placeControls()
            self.capsule.layoutSubtreeIfNeeded()
        }
    }

    private func showContent(animated: Bool) {
        // The sidebar's own button takes over from this one, so it is swapped, not faded.
        sidebarButton.isHidden = showsSidebar
        newTabButton.fade(shown: !self.showsSidebar, animated: animated)
        moreButton.fade(shown: !self.tabManager.tabs.isEmpty, animated: animated)
        capsule.fade(shown: !self.tabManager.tabs.isEmpty, animated: animated)
        capsuleContent.showsTitle = showsSidebar
    }

    override func layout() {
        super.layout()
        placeControls()
    }

    private func placeControls() {
        let side = Self.controlSize, gap = DS.Padding.s
        let y = (bounds.height - side) / 2
        var leading = gap + leadingInset
        place(sidebarButton, leading: leading, y: y, width: side, height: side)
        leading += side + gap
        place(newTabButton, leading: leading, y: y, width: side, height: side)
        leading += side + gap
        let trailing = bounds.width - gap - side
        place(moreButton, leading: trailing, y: y, width: side, height: side)
        let start = showsSidebar ? gap : leading
        place(capsule, leading: start, y: y, width: trailing - gap - start, height: side)
    }

    // MARK: - Buttons

    @objc private func toggleSidebar() {
        interface.showsSidebar.toggle()
    }

    @objc private func newTab(_ button: NSButton) {
        NewTabPopover.open(
            from: button,
            edge: button.isFlipped ? .maxY : .minY,
            tabManager: tabManager,
            scope: .allDevices,
            onOpen: {},
        )
    }

    @objc private func showMenu(_ button: NSButton) {
        let menu = TabMenu.moreMenu(in: tabManager, interface: interface)
        let below = button.isFlipped ? button.bounds.maxY + DS.Padding.s : -DS.Padding.s
        let x = isRightToLeft ? button.bounds.maxX - menu.size.width : 0
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: below), in: button)
    }
}

/// What the capsule shows: the chips, or the active tab's title. Its bare parts move the window.
private final class StripCapsuleContent: WindowDragView {
    private let tabManager: TabManager
    private let chips: TabChipsView
    private let title: ActiveTabTitleView

    var showsTitle = false {
        didSet {
            guard showsTitle != oldValue else { return }
            crossfade()
            showPart()
        }
    }

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        chips = TabChipsView(tabManager: tabManager, interface: interface)
        title = ActiveTabTitleView(tabManager: tabManager, interface: interface)
        super.init(frame: .zero)
        wantsLayer = true
        title.tab = tabManager.activeTab
        addSubview(chips)
        addSubview(title)
        showPart()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(_ motion: TabMotion?) {
        chips.update(motion)
        guard title.tab !== tabManager.activeTab else { return }
        if motion != nil, showsTitle {
            crossfade()
        }
        title.tab = tabManager.activeTab
    }

    private func showPart() {
        chips.isHidden = showsTitle
        title.isHidden = !showsTitle
    }

    override func layout() {
        super.layout()
        chips.frame = bounds
        title.frame = bounds
    }
}

/// The active tab's title and subtitle. Only the words themselves have the tab's menu; around them the capsule moves
/// the window.
private final class ActiveTabTitleView: NSView {
    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let title = TabTitleLabel(.labelEmphasis)
    private let subtitle = TabSubtitleLabel()

    weak var tab: TerminalTab? {
        didSet {
            title.tab = tab
            subtitle.tab = tab
        }
    }

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        super.init(frame: .zero)
        for label in [title, subtitle] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setContentHuggingPriority(.required, for: .horizontal)
            addSubview(label)
            label.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        // The folder gives way before the title does.
        title.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DS.Padding.l),
            subtitle.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: DS.Padding.s),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -DS.Padding.l),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil else { return nil }
        let words = title.frame.union(subtitle.frame).insetBy(dx: -DS.Padding.l, dy: -bounds.height)
        return words.contains(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }

    /// Made when it is asked for, so it is about the tab of that moment.
    override var menu: NSMenu? {
        get { tab.map { TabMenu.menu(for: $0, in: tabManager, interface: interface) } }
        set { super.menu = newValue }
    }

    override func accessibilityPerformShowMenu() -> Bool {
        menu?.popUp(positioning: nil, at: NSPoint(x: title.frame.minX, y: bounds.minY), in: self) ?? false
    }

    override func accessibilityLabel() -> String? {
        guard let tab else { return nil }
        return [TitleGlyphs.asText(tab.displayTitle), tab.secondaryTitle].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    override func accessibilityValue() -> Any? {
        guard let tab, tab.isRemote else { return nil }
        return tab.remoteHostName ?? String(localized: "Remote")
    }
}
