//
//  TabChipsView.swift
//  iGhostVT
//

import AppKit

/// The chips of the strip: they share its width, scroll sideways once they no longer fit, and one lifted chip is
/// carried between them, out into a window of its own, or onto the strip of another window.
///
/// Not an `NSScrollView`: under the title bar, macOS 26 frosts over whatever one of those shows.
final class TabChipsView: NSView {
    private static let minimumChipWidth: CGFloat = 154
    /// How far one line of an ordinary mouse wheel goes.
    private static let wheelLine: CGFloat = 12
    private static let spacing = DS.Padding.xs
    private static let margin = DS.Padding.xs

    /// Distances along the strip run from its leading edge.
    private struct Carry {
        let tab: TerminalTab
        /// Where on the chip the pointer holds it.
        let grip: CGFloat
        /// Where the pointer was when it lifted the chip.
        let start: CGPoint
        var pointer: CGFloat
        /// Not yet while the chip is only held, or on its way in from the end it was picked up at.
        var scrollsAtEnds = false
        var pulledOut: CGFloat = 0
        var target: Int
        var otherWindow: TabManager?
        var outcome = TabDragRules.Outcome.stay

        /// Pulled out of the strip, the chip waits in its slot: beside the strip it would be cut off.
        var isInStrip: Bool {
            switch outcome {
            case .stay, .reorder: true
            case .newWindow, .joinWindow: false
            }
        }
    }

    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    /// Holds the chips; scrolling moves it as a whole.
    private let row = FlippedView()
    private var chips: [TabChipView] = []
    private var scroll: CGFloat = 0
    private var laidOutWidth: CGFloat = 0
    private var activeTabID: UUID?
    private weak var hovered: TerminalTab?
    private var edgeScrolling: Task<Void, Never>?
    private var carry: Carry? {
        didSet {
            if carry == nil {
                edgeScrolling?.cancel()
                edgeScrolling = nil
            }
        }
    }

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(row)
        registerForDraggedTypes([TabPasteboardItem.type] + TabPasteboardItem.hoverTypes)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        update(nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    // MARK: - Chips

    /// Makes the chips match the model.
    func update(_ motion: TabMotion?) {
        let tabs = tabManager.tabs, oldWidth = chipWidth, oldActiveTabID = activeTabID
        activeTabID = tabManager.activeTabID
        if let carry, !tabs.contains(where: { $0 === carry.tab }) {
            self.carry = nil
        }
        var kept = Dictionary(uniqueKeysWithValues: chips.compactMap { chip in chip.tab.map { ($0.id, chip) } })
        var added: [TabChipView] = []
        chips = tabs.map { tab in
            if let chip = kept.removeValue(forKey: tab.id) { return chip }
            let chip = TabChipView(tabManager: tabManager, interface: interface)
            chip.strip = self
            chip.show(tab)
            added.append(chip)
            return chip
        }
        for chip in chips {
            chip.showsSelection = tabs.count > 1
            chip.isActive = chip.tab?.id == activeTabID
        }
        let removed = Array(kept.values)
        removed.forEach { $0.isLeaving = true }
        setAccessibilityChildren(chips)
        added.forEach(row.addSubview)
        guard laidOutWidth > 0 else {
            removed.forEach { $0.removeFromSuperview() }
            return
        }
        for chip in added {
            chip.alphaValue = motion == nil ? 1 : 0
            if let index = chips.firstIndex(of: chip) {
                place(chip, in: index)
                chip.layoutSubtreeIfNeeded()
            }
        }
        // Switching tabs asks for no motion of its own, but the strip still glides to a chip that was out of sight.
        let isSwitch = added.isEmpty && removed.isEmpty
        // Whatever else changes, someone looking at the other end of the strip is left there.
        let reveals = activeTabID != oldActiveTabID || chipWidth != oldWidth
        TabMotion.run(motion ?? (isSwitch ? .smooth : nil), {
            self.scroll(toShow: reveals ? self.tabManager.activeTab : nil)
            self.placeChips()
            added.forEach { $0.alphaValue = 1 }
            removed.forEach { $0.alphaValue = 0 }
        }, completion: {
            removed.forEach { $0.removeFromSuperview() }
        })
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        guard bounds.width != laidOutWidth else { return }
        laidOutWidth = bounds.width
        scroll(toShow: tabManager.activeTab)
        placeChips()
    }

    private var chipWidth: CGFloat {
        TabDragRules.chipLength(
            available: laidOutWidth - Self.margin * 2,
            count: chips.count,
            spacing: Self.spacing,
            minimum: Self.minimumChipWidth,
        )
    }

    /// One chip and one gap.
    private var step: CGFloat {
        chipWidth + Self.spacing
    }

    private func placeChips() {
        for (index, chip) in chips.enumerated() {
            place(chip, in: index)
            chip.applyLiftedLook()
            chip.layoutSubtreeIfNeeded()
        }
    }

    private func place(_ chip: TabChipView, in index: Int) {
        var slot = index
        if let carry, carry.isInStrip, let from = chips.firstIndex(where: { $0.tab === carry.tab }) {
            slot = TabDragRules.slot(of: index, whileCarrying: from, over: carry.target)
        }
        var leading = Self.margin + CGFloat(slot) * step
        if let carry, carry.isInStrip, chip.tab === carry.tab {
            leading = carry.pointer + scroll - carry.grip
        }
        // A lifted chip is a little larger. Its frame grows, not its layer: AppKit owns the transforms of those.
        let growth = chip.lift == nil ? 0 : chipWidth * 0.02
        let rise: CGFloat = chip.lift == nil ? 0 : 0.5
        row.place(
            chip,
            leading: leading - growth,
            y: Self.margin - rise,
            width: chipWidth + growth * 2,
            height: TabChipView.height + rise * 2,
        )
    }

    // MARK: - Scrolling

    private var scrollLimit: CGFloat {
        let content = Self.margin * 2 + CGFloat(chips.count) * step - Self.spacing
        // Sharing the width out rounds; what is left of that is nothing to scroll through.
        return content - laidOutWidth < 1 ? 0 : content - laidOutWidth
    }

    private func scroll(to position: CGFloat) {
        scroll = min(max(position, 0), scrollLimit)
        let width = laidOutWidth + scrollLimit
        place(row, leading: -scroll, y: 0, width: width, height: bounds.height)
    }

    /// Scrolls no further than it takes to show the chip of `tab` whole, and never past the ends.
    private func scroll(toShow tab: TerminalTab?) {
        var position = scroll
        if carry == nil, let index = chips.firstIndex(where: { $0.tab === tab }) {
            let start = CGFloat(index) * step
            position = min(max(position, start + chipWidth + Self.margin * 2 - laidOutWidth), start)
        }
        scroll(to: position)
    }

    override func scrollWheel(with event: NSEvent) {
        guard scrollLimit > 0, carry == nil else { return super.scrollWheel(with: event) }
        var travel = isRightToLeft ? event.scrollingDeltaX : -event.scrollingDeltaX
        if !event.hasPreciseScrollingDeltas {
            // An ordinary wheel turns only up and down.
            if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
                travel = -event.scrollingDeltaY
            }
            travel *= Self.wheelLine
        }
        scroll(to: scroll + travel)
    }

    // MARK: - Carrying a chip

    func lift(_ chip: TabChipView, heldBy press: NSEvent) {
        guard carry == nil, let tab = chip.tab, let index = chips.firstIndex(of: chip) else { return }
        let point = convert(press.locationInWindow, from: nil)
        let pointer = fromLeading(point.x)
        carry = Carry(
            tab: tab,
            grip: pointer + scroll - Self.margin - CGFloat(index) * step,
            start: CGPoint(x: pointer, y: point.y),
            pointer: pointer,
            target: index,
        )
        chip.prepareLiftedPlate()
        chip.lift = .reordering
        DS.animate(.snappy) { self.placeChips() }
        edgeScrolling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 16_000_000)
                guard let self else { return }
                scrollNearEdge(over: 0.016)
            }
        }
    }

    func carry(_ chip: TabChipView, to event: NSEvent) {
        guard var carry, chip.tab === carry.tab else { return }
        let point = convert(event.locationInWindow, from: nil)
        carry.pointer = fromLeading(point.x)
        carry.pulledOut = abs(point.y - carry.start.y)
        let speed = TabDragRules.autoscrollSpeed(at: carry.pointer, length: laidOutWidth)
        let travel = carry.pointer - carry.start.x
        if speed == 0 || (abs(travel) > TabDragRules.dragStart && travel * speed > 0) {
            carry.scrollsAtEnds = true
        }
        carry.otherWindow = window.flatMap { window in
            TabWindowMove.canMerge(carry.tab)
                ? otherStrip(under: window.convertPoint(toScreen: event.locationInWindow))
                : nil
        }
        self.carry = carry
        followPointer(chip)
    }

    /// Held near an end of a strip that has more chips past it.
    private func scrollNearEdge(over interval: TimeInterval) {
        guard let carry, carry.isInStrip, carry.scrollsAtEnds, scrollLimit > 0,
              let chip = chips.first(where: { $0.tab === carry.tab })
        else { return }
        let speed = TabDragRules.autoscrollSpeed(at: carry.pointer, length: laidOutWidth)
        guard speed != 0 else { return }
        scroll(to: scroll + speed * interval)
        followPointer(chip)
    }

    private func followPointer(_ chip: TabChipView) {
        guard var carry, let index = chips.firstIndex(of: chip), let slots = tabManager.slots(for: carry.tab) else {
            return
        }
        let wasInStrip = carry.isInStrip, previousTarget = carry.target
        let leading = carry.pointer + scroll - carry.grip
        let offset = leading - Self.margin - CGFloat(index) * step
        let target = TabDragRules.targetIndex(from: index, offset: offset, step: step, count: chips.count)
        carry.target = min(max(target, slots.lowerBound), slots.upperBound)
        carry.outcome = TabDragRules.outcome(
            target: carry.target,
            from: index,
            crossDistance: carry.pulledOut,
            isOverOtherWindow: carry.otherWindow != nil,
            canMove: carry.otherWindow != nil || TabWindowMove.canMove(carry.tab, in: tabManager),
        )
        self.carry = carry
        chip.lift = switch carry.outcome {
        case .stay, .reorder: .reordering
        case .newWindow: .toNewWindow
        case .joinWindow: .toOtherWindow
        }
        if carry.isInStrip != wasInStrip {
            DS.animate(.snappy) { self.placeChips() }
            return
        }
        guard carry.isInStrip else { return }
        // The carried chip stays under the pointer; only the ones making room for it glide.
        place(chip, in: index)
        if carry.target != previousTarget {
            DS.animate(.smooth) {
                for (index, other) in self.chips.enumerated() where other !== chip {
                    self.place(other, in: index)
                }
            }
        }
    }

    func drop(_ chip: TabChipView, with event: NSEvent) {
        carry(chip, to: event)
        guard let carry, carry.tab === chip.tab else { return }
        let tabs = tabManager.tabs
        switch carry.outcome {
        case .stay:
            break
        case let .reorder(index):
            if tabs.indices.contains(index) {
                tabManager.moveTab(carry.tab, toSlotOf: tabs[index])
            }
        case .newWindow:
            AppWindows.openWindow(for: carry.tab, from: tabManager, at: newWindowOrigin(for: event))
        case .joinWindow:
            if let other = carry.otherWindow {
                TabWindowMove.merge(.init(tab: carry.tab, window: tabManager), into: other)
            }
        }
        // Last: it goes from under the pointer to where it is now, and the strip scrolls no further than that.
        settle(chip)
    }

    /// Whatever cut the drag short, the chip only goes back to its slot.
    func cancelCarry(of chip: TabChipView) {
        guard let carry, carry.tab === chip.tab else { return }
        settle(chip)
    }

    private func settle(_ chip: TabChipView) {
        carry = nil
        chip.lift = nil
        DS.animate(.smooth, {
            self.scroll(toShow: chip.tab)
            self.placeChips()
            // Its tab may have gone to another window.
            chip.applyLiftedLook()
        }, completion: { chip.removeLiftedPlate() })
    }

    private func fromLeading(_ x: CGFloat) -> CGFloat {
        isRightToLeft ? bounds.width - x : x
    }

    /// The window in front at `point`, if that is another terminal window's strip. Over this window none counts.
    private func otherStrip(under point: NSPoint) -> TabManager? {
        guard let window, !window.frame.contains(point),
              let front = NSApp.orderedWindows.first(where: { $0.isVisible && $0.frame.contains(point) }),
              let controller = front.windowController as? TerminalWindowController,
              point.y >= front.frame.maxY - TabStripView.height
        else { return nil }
        return controller.tabManager
    }

    /// Puts the new window's first chip under the pointer.
    private func newWindowOrigin(for event: NSEvent) -> CGPoint? {
        guard let point = window?.convertPoint(toScreen: event.locationInWindow) else { return nil }
        return CGPoint(x: point.x - TabStripView.firstChipGrip.width, y: point.y + TabStripView.firstChipGrip.height)
    }
}

// MARK: - What is dragged in

extension TabChipsView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !TabPasteboardItem.isTab(sender) else {
            return TabPasteboardItem.outcome(of: sender, in: tabManager) == .refuse ? [] : .move
        }
        hover(over: tab(under: sender))
        return []
    }

    override func draggingExited(_: NSDraggingInfo?) {
        hover(over: nil)
    }

    override func draggingEnded(_: NSDraggingInfo) {
        hover(over: nil)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        TabPasteboardItem.drop(sender, in: tabManager, inSlotOf: tab(under: sender))
    }

    private func hover(over tab: TerminalTab?) {
        guard tab !== hovered else { return }
        if let hovered {
            TabDragHover.leave(hovered)
        }
        hovered = tab
        if let tab {
            TabDragHover.enter(tab, in: tabManager)
        }
    }

    private func tab(under info: NSDraggingInfo) -> TerminalTab? {
        let point = row.convert(info.draggingLocation, from: nil)
        return chips.first { $0.frame.contains(point) }?.tab
    }
}
