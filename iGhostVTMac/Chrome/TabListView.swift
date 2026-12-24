//
//  TabListView.swift
//  iGhostVT
//

import AppKit

/// Tabs laid out one by one, as rows or as cards, which can be dragged to another slot or to another window. The slots
/// make room while a tab hovers over them; the model changes only once it is let go.
class TabListView: FlippedView {
    /// The tab being dragged over this list, or out of it.
    private struct Carried {
        let tab: TerminalTab
        /// Out of this list, not another window's.
        let isOwn: Bool
        /// Where it would go now. nil keeps no room for it.
        var slot: Int?
    }

    let tabManager: TabManager
    let interface: WindowInterfaceState
    private(set) var items: [UUID: TabListItemView] = [:]
    /// Where each listed tab goes, and the room kept for one from another window.
    private(set) var frames: [UUID: NSRect] = [:]
    private var carried: Carried?
    private weak var hovered: TerminalTab?

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes([TabPasteboardItem.type] + TabPasteboardItem.hoverTypes)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - For the subclass

    func makeItem() -> TabListItemView {
        fatalError("makeItem() must be overridden")
    }

    /// Lays out `tabs` in this order and returns a frame for each one that shows.
    func arrange(_: [TerminalTab]) -> [UUID: NSRect] {
        fatalError("arrange(_:) must be overridden")
    }

    /// The list's height may have changed. Called inside the animation.
    var onArrange: () -> Void = {}

    // MARK: - Items

    /// Makes the list match the model.
    func update(_ motion: TabMotion?) {
        let tabs = tabManager.tabs
        if let carried, carried.isOwn, !tabs.contains(where: { $0 === carried.tab }) {
            self.carried = nil
        }
        var removed = items
        for tab in tabs where removed.removeValue(forKey: tab.id) == nil {
            let item = makeItem()
            item.list = self
            item.show(tab)
            item.isHidden = true
            items[tab.id] = item
            addSubview(item)
        }
        for id in removed.keys {
            items[id] = nil
        }
        for item in items.values {
            item.isActive = item.tab?.id == tabManager.activeTabID
        }
        rearrange(motion, removing: Array(removed.values))
    }

    private func rearrange(_ motion: TabMotion?, removing removed: [TabListItemView] = []) {
        guard bounds.width > 0 else {
            removed.forEach { $0.removeFromSuperview() }
            return
        }
        frames = arrange(order)
        for (id, item) in items where item.isHidden {
            guard let frame = frames[id] else { continue }
            // It shows up in its place, not on its way there.
            place(item, in: frame)
            item.alphaValue = 0
            item.isHidden = false
        }
        TabMotion.run(motion, {
            self.placeItems()
            removed.forEach { $0.alphaValue = 0 }
        }, completion: { [weak self] in
            removed.forEach { $0.removeFromSuperview() }
            self?.hideUnlistedItems()
        })
        setAccessibilityChildren(accessibilityOrder())
    }

    private func placeItems() {
        for (id, item) in items {
            guard let frame = frames[id] else {
                item.alphaValue = 0
                continue
            }
            item.alphaValue = id == carried?.tab.id ? 0 : 1
            place(item, in: frame)
        }
        onArrange()
    }

    private func place(_ item: TabListItemView, in frame: NSRect) {
        place(item, leading: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
        item.layoutSubtreeIfNeeded()
    }

    /// Faded out, an item would still take clicks.
    private func hideUnlistedItems() {
        for (id, item) in items where frames[id] == nil {
            item.isHidden = true
        }
    }

    /// The items from first to last; the subclass adds what stands between them.
    func accessibilityOrder() -> [NSView] {
        tabManager.tabs.compactMap { frames[$0.id] == nil ? nil : items[$0.id] }
    }

    /// The tabs as they show: the one being dragged is in the slot it hovers over.
    private var order: [TerminalTab] {
        var tabs = tabManager.tabs
        guard let carried, let slot = carried.slot else { return tabs }
        tabs.removeAll { $0 === carried.tab }
        tabs.insert(carried.tab, at: min(slot, tabs.count))
        return tabs
    }

    private var laidOutWidth: CGFloat = 0

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard newSize.width != laidOutWidth else { return }
        laidOutWidth = newSize.width
        update(nil)
    }

    private func tab(at point: NSPoint) -> TerminalTab? {
        let x = isRightToLeft ? bounds.width - point.x : point.x
        return order.first { frames[$0.id]?.contains(NSPoint(x: x, y: point.y)) == true }
    }

    // MARK: - Dragging out

    func dragBegan(_ item: TabListItemView) {
        guard let tab = item.tab else { return }
        carried = Carried(tab: tab, isOwn: true, slot: ownSlot(of: tab))
        item.alphaValue = 0
    }

    func dragEnded() {
        carried = nil
        update(.smooth)
    }

    // MARK: - Dragging in

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        enclosingScrollView?.scrollNearEdge(under: sender)
        let tab = tab(at: convert(sender.draggingLocation, from: nil))
        guard TabPasteboardItem.isTab(sender) else {
            hover(over: tab)
            return []
        }
        guard TabPasteboardItem.outcome(of: sender, in: tabManager) != .refuse,
              let source = TabPasteboardItem.source(of: sender)
        else { return [] }
        makeRoom(for: source.tab, over: tab)
        return .move
    }

    override func draggingExited(_: NSDraggingInfo?) {
        hover(over: nil)
        takeBackRoom()
    }

    override func draggingEnded(_: NSDraggingInfo) {
        hover(over: nil)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let tabs = tabManager.tabs
        let neighbor = carried?.slot.flatMap { tabs.indices.contains($0) ? tabs[$0] : nil }
        let landing = carried.flatMap { frames[$0.tab.id] }
        // The list's own row stays hidden until the picture of it has landed on it.
        if carried?.isOwn == false { carried = nil }
        guard TabPasteboardItem.drop(sender, in: tabManager, inSlotOf: neighbor) else { return false }
        if let landing {
            let x = isRightToLeft ? bounds.width - landing.maxX : landing.minX
            let frame = NSRect(origin: NSPoint(x: x, y: landing.minY), size: landing.size)
            sender.animatesToDestination = true
            sender.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self]) { item, _, _ in
                item.draggingFrame = frame
            }
        }
        return true
    }

    private func makeRoom(for tab: TerminalTab, over hovered: TerminalTab?) {
        let ownSlot = ownSlot(of: tab)
        var next = Carried(tab: tab, isOwn: ownSlot != nil, slot: ownSlot)
        if let carried, carried.tab === tab { next = carried }
        // Over the room it already has, or past the ends of the list, it keeps its slot.
        if let hovered, hovered !== tab, let slot = order.firstIndex(where: { $0 === hovered }) {
            if let slots = tabManager.slots(ofDevice: tab.remoteHostID) {
                // A tab from another window adds a slot to the ones there are.
                next.slot = min(max(slot, slots.lowerBound), slots.upperBound + (next.isOwn ? 0 : 1))
            } else {
                next.slot = nil
            }
        }
        guard next.slot != carried?.slot || carried?.tab !== tab else { return }
        carried = next
        rearrange(.smooth)
    }

    /// The tab left the list: its own goes back where it was, and the room for another window's closes.
    private func takeBackRoom() {
        guard let carried else { return }
        if carried.isOwn {
            self.carried?.slot = ownSlot(of: carried.tab)
        } else {
            self.carried = nil
        }
        rearrange(.smooth)
    }

    private func ownSlot(of tab: TerminalTab) -> Int? {
        tabManager.tabs.firstIndex { $0 === tab }
    }

    private func hover(over tab: TerminalTab?) {
        if let hovered, hovered !== tab {
            TabDragHover.leave(hovered)
        }
        hovered = tab
        if let tab {
            TabDragHover.enter(tab, in: tabManager)
        }
    }
}

/// A row or a card: a click selects its tab, and pulling it lifts it out of the list.
class TabListItemView: TabItemView, NSDraggingSource {
    private static let dragDistance: CGFloat = 4

    weak var list: TabListView?
    private var press: NSEvent?

    /// The corners of what follows the pointer.
    var dragImageRadius: CGFloat {
        DS.Radius.m
    }

    override func mouseDown(with event: NSEvent) {
        press = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let tab else { return }
        let start = press.locationInWindow, now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) >= Self.dragDistance else { return }
        self.press = nil
        let item = NSDraggingItem(pasteboardWriter: TabPasteboardItem.item(for: tab))
        item.setDraggingFrame(bounds, contents: picture())
        list?.dragBegan(self)
        beginDraggingSession(with: [item], event: press, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        press = nil
        if holds(event) {
            select()
        }
    }

    /// On the theme's color, or the text would float over whatever it passes.
    private func picture() -> NSImage? {
        guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: bitmap)
        let radius = dragImageRadius
        let appearance = effectiveAppearance
        return NSImage(size: bounds.size, flipped: false) { rect in
            appearance.performAsCurrentDrawingAppearance {
                let plate = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                AppTheme.shared.backgroundColor.withAlphaComponent(1).setFill()
                plate.fill()
                plate.addClip()
                bitmap.draw(in: rect)
            }
            return true
        }
    }

    func draggingSession(
        _: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext,
    ) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_: NSDraggingSession, endedAt _: NSPoint, operation _: NSDragOperation) {
        list?.dragEnded()
    }
}

private extension NSScrollView {
    /// One small step towards whichever end the pointer rests at; AppKit keeps asking while it does.
    func scrollNearEdge(under info: NSDraggingInfo) {
        guard let documentView else { return }
        let zone: CGFloat = 24
        let visible = documentView.visibleRect
        let y = documentView.convert(info.draggingLocation, from: nil).y
        var origin = contentView.bounds.origin
        if y < visible.minY + zone {
            origin.y -= 8
        } else if y > visible.maxY - zone {
            origin.y += 8
        } else {
            return
        }
        let target = contentView.constrainBoundsRect(NSRect(origin: origin, size: contentView.bounds.size)).origin
        guard target != contentView.bounds.origin else { return }
        contentView.scroll(to: target)
        reflectScrolledClipView(contentView)
    }
}
