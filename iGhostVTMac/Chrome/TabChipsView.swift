//
//  TabChipsView.swift
//  iGhostVT
//

import AppKit
import Combine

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

    private struct Carry {
        let tab: TerminalTab
        /// Where on the chip the pointer holds it, from the chip's leading edge.
        let grip: CGFloat
        let startY: CGFloat
        /// The chip's leading edge in this view.
        var leading: CGFloat
        var target: Int
        var outcome = TabDragRules.Outcome.stay
        var otherWindow: TabManager?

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
    private var chips: [TabChipView] = []
    /// How far the chips are scrolled, from the leading edge.
    private var scroll: CGFloat = 0
    private var carry: Carry?
    private var laidOutWidth: CGFloat = 0
    private weak var hovered: TerminalTab?

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        registerForDraggedTypes([TabPasteboardItem.type] + TabPasteboardItem.hoverTypes)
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

    // MARK: - Chips

    /// Makes the chips match the model.
    func update(_ motion: TabMotion?) {
        let tabs = tabManager.tabs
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
            chip.isActive = chip.tab?.id == tabManager.activeTabID
        }
        let removed = Array(kept.values)
        setAccessibilityChildren(chips)
        guard laidOutWidth > 0 else {
            added.forEach(addSubview)
            removed.forEach { $0.removeFromSuperview() }
            needsLayout = true
            return
        }
        scroll = scrollShowingActiveTab()
        for chip in added {
            chip.alphaValue = motion == nil ? 1 : 0
            addSubview(chip)
            if let index = chips.firstIndex(of: chip) {
                place(chip, in: index)
            }
        }
        // Switching tabs asks for no motion of its own, but the strip still glides to a chip that was out of sight.
        let isSwitch = added.isEmpty && removed.isEmpty
        TabMotion.run(motion ?? (isSwitch ? .smooth : nil), {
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
        scroll = scrollShowingActiveTab()
        placeChips()
    }

    private var chipWidth: CGFloat {
        TabDragRules.chipLength(
            available: laidOutWidth - Self.margin * 2,
            count: max(chips.count, 1),
            spacing: Self.spacing,
            minimum: Self.minimumChipWidth,
        )
    }

    private var step: CGFloat {
        chipWidth + Self.spacing
    }

    private var scrollLimit: CGFloat {
        let content = Self.margin * 2 + CGFloat(chips.count) * step - Self.spacing
        // Sharing the width out rounds; what is left of that is nothing to scroll through.
        let hidden = content - laidOutWidth
        return hidden < 1 ? 0 : hidden
    }

    /// The least scrolling that brings the chip at `index` fully into view.
    private func scroll(showing index: Int?) -> CGFloat {
        let limit = scrollLimit
        guard limit > 0 else { return 0 }
        var scroll = scroll
        if let index {
            let start = Self.margin + CGFloat(index) * step
            scroll = min(max(scroll, start + chipWidth + Self.margin - laidOutWidth), start - Self.margin)
        }
        return min(max(scroll, 0), limit)
    }

    private func scrollShowingActiveTab() -> CGFloat {
        scroll(showing: carry == nil ? chips.firstIndex { $0.isActive } : nil)
    }

    private func placeChips() {
        for (index, chip) in chips.enumerated() {
            place(chip, in: index)
            chip.applyLiftedLook()
            chip.layoutSubtreeIfNeeded()
        }
    }

    private func place(_ chip: TabChipView, in index: Int) {
        var leading = Self.margin + CGFloat(index) * step - scroll
        if let carry {
            if chip.tab === carry.tab {
                if carry.isInStrip { leading = carry.leading }
            } else if carry.isInStrip, let from = chips.firstIndex(where: { $0.tab === carry.tab }) {
                leading += CGFloat(makingRoom(at: index, from: from, to: carry.target)) * step
            }
        }
        place(chip, leading: leading, y: Self.margin, width: chipWidth, height: TabChipView.height)
    }

    /// -1, 0 or 1: which way the chip at `index` steps aside for one carried `from` a slot `to` another.
    private func makingRoom(at index: Int, from: Int, to target: Int) -> Int {
        if index > from, index <= target { return -1 }
        if index < from, index >= target { return 1 }
        return 0
    }

    // MARK: - Scrolling

    override func scrollWheel(with event: NSEvent) {
        let limit = scrollLimit
        guard limit > 0, carry == nil else { return super.scrollWheel(with: event) }
        var travel = isRightToLeft ? event.scrollingDeltaX : -event.scrollingDeltaX
        if !event.hasPreciseScrollingDeltas {
            // An ordinary wheel turns only up and down.
            if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
                travel = -event.scrollingDeltaY
            }
            travel *= Self.wheelLine
        }
        let moved = min(max(scroll + travel, 0), limit)
        guard moved != scroll else { return }
        scroll = moved
        placeChips()
    }

    // MARK: - Carrying a chip

    func lift(_ chip: TabChipView, heldBy press: NSEvent) {
        guard carry == nil, let tab = chip.tab, let index = chips.firstIndex(of: chip) else { return }
        let point = convert(press.locationInWindow, from: nil)
        let leading = Self.margin + CGFloat(index) * step - scroll
        carry = Carry(
            tab: tab,
            grip: fromLeading(point.x) - leading,
            startY: point.y,
            leading: leading,
            target: index,
        )
        chip.prepareLiftedPlate()
        chip.lift = .reordering
        DS.animate(.snappy) { chip.applyLiftedLook() }
    }

    func carry(_ chip: TabChipView, to event: NSEvent) {
        guard var carry, chip.tab === carry.tab, let index = chips.firstIndex(of: chip),
              let slots = tabManager.slots(for: carry.tab)
        else { return }
        let point = convert(event.locationInWindow, from: nil)
        carry.leading = fromLeading(point.x) - carry.grip
        let offset = carry.leading + scroll - Self.margin - CGFloat(index) * step
        let target = TabDragRules.targetIndex(from: index, offset: offset, step: step, count: chips.count)
        carry.target = min(max(target, slots.lowerBound), slots.upperBound)
        carry.otherWindow = window.flatMap { window in
            TabWindowMove.canMerge(carry.tab)
                ? otherStrip(under: window.convertPoint(toScreen: event.locationInWindow))
                : nil
        }
        let previous = self.carry
        carry.outcome = TabDragRules.outcome(
            target: carry.target,
            from: index,
            crossDistance: abs(point.y - carry.startY),
            isOverOtherWindow: carry.otherWindow != nil,
            canMove: carry.otherWindow != nil || TabWindowMove.canMove(carry.tab, in: tabManager),
        )
        self.carry = carry
        chip.lift = switch carry.outcome {
        case .stay, .reorder: .reordering
        case .newWindow: .toNewWindow
        case .joinWindow: .toOtherWindow
        }
        if carry.isInStrip != previous?.isInStrip {
            DS.animate(.snappy) { self.placeChips() }
        } else if carry.isInStrip {
            // The carried chip stays under the pointer; only the ones making room for it move by themselves.
            place(chip, in: index)
            if carry.target != previous?.target {
                scroll = scroll(showing: carry.target)
                DS.animate(.smooth) { self.placeChips(except: chip) }
            }
        }
    }

    func drop(_ chip: TabChipView, with event: NSEvent) {
        carry(chip, to: event)
        guard let carry, carry.tab === chip.tab else { return }
        let tabs = tabManager.tabs
        settle(chip)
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
    }

    /// Whatever cut the drag short, the chip only goes back to its slot.
    func cancelCarry(of chip: TabChipView) {
        guard let carry, carry.tab === chip.tab else { return }
        settle(chip)
    }

    private func settle(_ chip: TabChipView) {
        carry = nil
        chip.lift = nil
        DS.animate(.smooth, { self.placeChips() }, completion: { chip.removeLiftedPlate() })
    }

    private func placeChips(except carried: TabChipView) {
        for (index, chip) in chips.enumerated() where chip !== carried {
            place(chip, in: index)
        }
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
        let tab = tab(under: sender)
        guard !TabPasteboardItem.isTab(sender) else {
            return TabPasteboardItem.outcome(of: sender, in: tabManager) == .refuse ? [] : .move
        }
        hover(over: tab)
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
        if let hovered, hovered !== tab {
            TabDragHover.leave(hovered)
        }
        hovered = tab
        if let tab {
            TabDragHover.enter(tab, in: tabManager)
        }
    }

    private func tab(under info: NSDraggingInfo) -> TerminalTab? {
        let point = convert(info.draggingLocation, from: nil)
        return chips.first { $0.frame.contains(point) }?.tab
    }
}
