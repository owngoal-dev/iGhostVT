//
//  TabOverviewView.swift
//  iGhostVT
//

import AppKit
import Combine

/// All tabs as cards, over the whole window. Nothing under it gets a click, and while it has the keyboard no key
/// either.
final class TabOverviewView: FlippedView {
    private static let barHeight: CGFloat = 34

    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let onClose: () -> Void
    private let titleBar = WindowDragView()
    private let scrollView = NSScrollView()
    private let cards: TabCardsView
    private let settingsButton: GlassButton
    private let closeAllButton: GlassButton
    private let doneButton: GlassButton
    private var observations: Set<AnyCancellable> = []

    init(tabManager: TabManager, interface: WindowInterfaceState, onClose: @escaping () -> Void) {
        self.tabManager = tabManager
        self.interface = interface
        self.onClose = onClose
        cards = TabCardsView(tabManager: tabManager, interface: interface, onClose: onClose)
        settingsButton = GlassButton(symbol: "gearshape", label: String(localized: "Settings"))
        closeAllButton = GlassButton(title: String(localized: "Close All"), role: .control, color: .systemRed)
        doneButton = GlassButton(title: String(localized: "Done"), role: .controlEmphasis)
        super.init(frame: .zero)
        wantsLayer = true

        scrollView.documentView = cards
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        settingsButton.button.onPress = { SettingsWindow.open(showing: nil) }
        closeAllButton.button.onPress = { [weak self] in self?.requestCloseAll() }
        doneButton.button.onPress = onClose
        for view in [scrollView, titleBar, settingsButton, closeAllButton, doneButton] {
            addSubview(view)
        }

        cards.onArrange = { [weak self] in
            self?.cards.placeNewCard()
            self?.placeCards()
        }
        cards.update(nil)
        closeAllButton.isHidden = tabManager.tabs.isEmpty
        observe()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityModal(true)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func observe() {
        tabManager.didChange.sink { [weak self] motion in
            guard let self else { return }
            cards.update(motion)
            closeAllButton.fade(shown: !self.tabManager.tabs.isEmpty, animated: motion != nil)
        }.store(in: &observations)
        AppTheme.shared.didChange.sink { [weak self] in
            self?.needsDisplay = true
            self?.cards.updateColors()
        }.store(in: &observations)
        // The cards' own labels hear of it in no set order.
        DS.textSizeDidChange.receive(on: DispatchQueue.main).sink { [weak self] in
            self?.needsLayout = true
            self?.cards.update(nil)
        }.store(in: &observations)
    }

    // MARK: - Layout

    override var isOpaque: Bool {
        true
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        layer?.backgroundColor = AppTheme.shared.backgroundColor.withAlphaComponent(1).cgColor
    }

    override func layout() {
        super.layout()
        titleBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: TabStripView.height)
        let height = Self.barHeight, side = DS.Padding.l
        let y = bounds.height - side - height
        place(settingsButton, leading: side, y: y, width: settingsButton.fittingWidth, height: height)
        let doneWidth = doneButton.fittingWidth, closeAllWidth = closeAllButton.fittingWidth
        place(doneButton, leading: bounds.width - side - doneWidth, y: y, width: doneWidth, height: height)
        place(closeAllButton, leading: (bounds.width - closeAllWidth) / 2, y: y, width: closeAllWidth, height: height)
        scrollView.frame = NSRect(
            x: 0,
            y: TabStripView.height,
            width: bounds.width,
            height: max(0, y - DS.Padding.s - TabStripView.height),
        )
        placeCards()
    }

    private func placeCards() {
        // Down to the end of the window, so a card dragged past the last one still is over the list.
        let height = max(cards.contentHeight, scrollView.bounds.height)
        cards.setFrameSize(NSSize(width: scrollView.bounds.width, height: height))
    }

    // MARK: - Input

    override var acceptsFirstResponder: Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\u{1B}" {
            onClose()
        } else {
            // AppKit has asked the menu bar about keys with ⌘ or ⌃ only.
            MainMenu.perform(event)
        }
    }

    override func cancelOperation(_: Any?) {
        onClose()
    }

    override func mouseDown(with _: NSEvent) {}
    override func mouseDragged(with _: NSEvent) {}
    override func mouseUp(with _: NSEvent) {}
    override func rightMouseDown(with _: NSEvent) {}
    override func rightMouseUp(with _: NSEvent) {}
    override func otherMouseDown(with _: NSEvent) {}
    override func otherMouseUp(with _: NSEvent) {}
    override func scrollWheel(with _: NSEvent) {}

    override func accessibilityPerformCancel() -> Bool {
        onClose()
        return true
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
        ).present(in: window)
    }
}

/// The title, the cards and the card that opens another tab. They scroll together.
private final class TabCardsView: TabListView {
    private static let minimumWidth: CGFloat = 123
    private static let maximumWidth: CGFloat = 216
    private static let columnSpacing: CGFloat = 11
    private static let rowSpacing = DS.Padding.m
    private static let margin = DS.Padding.l
    private static let newCardHeight: CGFloat = 146

    private(set) var contentHeight: CGFloat = 0
    private let onClose: () -> Void
    private let title = StyledLabel(.title)
    private let newCard = PlainButton(label: String(localized: "New Tab"))
    private let newCardPlate = PlateView(radius: TabCardView.radius)
    private let plus = GlyphView("plus", role: .symbol, color: .secondaryLabelColor)
    private var newCardFrame = NSRect.zero

    init(tabManager: TabManager, interface: WindowInterfaceState, onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(tabManager: tabManager, interface: interface)
        title.alignment = .center
        title.setAccessibilityRole(.staticText)
        newCard.addSubview(newCardPlate)
        newCard.addSubview(plus)
        newCard.onPress = { [weak self] in self?.openNewTab() }
        addSubview(title)
        addSubview(newCard)
        updateColors()
    }

    override func makeItem() -> TabListItemView {
        let card = TabCardView(tabManager: tabManager, interface: interface)
        card.onSelect = onClose
        return card
    }

    override func update(_ motion: TabMotion?) {
        let count = tabManager.tabs.count
        title.stringValue = count == 0 ? String(localized: "No Tabs") : tabManager.tabCountText
        super.update(motion)
    }

    func updateColors() {
        newCardPlate.border = .init(color: AppTheme.shared.hairlineColor, width: 1, dash: [4.5, 3])
        for case let card as TabCardView in items.values {
            card.updateColors()
        }
    }

    override func arrange(_ tabs: [TerminalTab]) -> [UUID: NSRect] {
        let margin = Self.margin
        let grid = OverviewGrid.columns(
            width: bounds.width - margin * 2,
            minimum: Self.minimumWidth,
            maximum: Self.maximumWidth,
            spacing: Self.columnSpacing,
        )
        let columns = CGFloat(grid.count)
        let left = (bounds.width - columns * grid.width - (columns - 1) * Self.columnSpacing) / 2
        let titleHeight = title.intrinsicContentSize.height
        title.frame = NSRect(x: margin, y: margin, width: bounds.width - margin * 2, height: titleHeight)
        let top = margin + titleHeight + margin
        let height = TabCardView.height
        func frame(at index: Int, height: CGFloat) -> NSRect {
            NSRect(
                x: left + CGFloat(index % grid.count) * (grid.width + Self.columnSpacing),
                y: top + CGFloat(index / grid.count) * (TabCardView.height + Self.rowSpacing),
                width: grid.width,
                height: height,
            )
        }
        newCardFrame = frame(at: tabs.count, height: Self.newCardHeight)
        if tabs.count % grid.count != 0 {
            newCardFrame.origin.y += (height - Self.newCardHeight) / 2
        }
        let lastCard = tabs.isEmpty ? 0 : frame(at: tabs.count - 1, height: height).maxY
        contentHeight = max(newCardFrame.maxY, lastCard) + margin
        return Dictionary(uniqueKeysWithValues: tabs.enumerated().map { index, tab in
            (tab.id, frame(at: index, height: height))
        })
    }

    /// Call inside the animation that moves the cards.
    func placeNewCard() {
        place(
            newCard,
            leading: newCardFrame.minX,
            y: newCardFrame.minY,
            width: newCardFrame.width,
            height: newCardFrame.height,
        )
        newCardPlate.frame = newCard.bounds
        plus.frame = newCard.bounds
    }

    override func accessibilityOrder() -> [NSView] {
        [title] + super.accessibilityOrder() + [newCard]
    }

    private func openNewTab() {
        NewTabPopover.open(
            from: newCard,
            edge: newCard.isFlipped ? .maxY : .minY,
            tabManager: tabManager,
            scope: .allDevices,
            onOpen: onClose,
        )
    }
}

/// A capsule of glass with one thing to press in it.
private final class GlassButton: NSView {
    let button: PlainButton
    private let content: NSView
    private let glass = GlassView(shape: .capsule)

    convenience init(symbol: String, label: String) {
        self.init(GlyphView(symbol, role: .control), label: label)
    }

    convenience init(title: String, role: DS.TextRole, color: NSColor = .labelColor) {
        let text = StyledLabel(role, color: color)
        text.stringValue = title
        self.init(text, label: title)
    }

    private init(_ content: NSView, label: String) {
        self.content = content
        button = PlainButton(label: label)
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
        glass.contentView = button
        addSubview(glass)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// A symbol sits in a circle, a word in a capsule.
    var fittingWidth: CGFloat {
        content is GlyphView ? 34 : ceil(content.intrinsicContentSize.width) + DS.Padding.l * 2
    }

    override func layout() {
        super.layout()
        glass.frame = bounds
    }
}
