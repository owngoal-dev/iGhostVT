//
//  TabChipsView.swift
//  iGhostVT
//

import Combine
import UIKit
import UniformTypeIdentifiers

/// A window's tabs in a row (the top strip) or a column (the Duo's side strip), scrolling once they do not fit.
///
/// A held chip is carried by a press of the strip's own rather than by system drag and drop, which lifts later and
/// cannot show on the chip what letting go will do. The tabs change places when it is let go, not on the way: until
/// then the others only make room.
final class TabChipsView: UIView {
    private static let minimumWidth: CGFloat = 200
    private static let gap = DS.Padding.xs

    private struct Carried {
        let tab: TerminalTab
        /// Where the finger took hold, in the strip.
        let grip: CGPoint
        /// The same along the tabs, which may scroll under the finger, and where the chip began then.
        let gripAlong: CGFloat
        let startAlong: CGFloat
        var isMoving = false
        var along: CGFloat
        var outcome = TabDragRules.Outcome.stay
        var destination: TabManager?

        var leavesStrip: Bool {
            outcome == .newWindow || outcome == .joinWindow
        }
    }

    private let tabManager: TabManager
    private let axis: NSLayoutConstraint.Axis
    private let scrollView = UIScrollView()
    private let press = UILongPressGestureRecognizer()
    private var chips: [TerminalTab.ID: TabChipView] = [:]
    private var shownActiveID: TerminalTab.ID?
    private var carried: Carried?
    private var autoscroll: CADisplayLink?
    private weak var hoveredTab: TerminalTab?
    private var tabChanges: AnyCancellable?

    init(tabManager: TabManager, axis: NSLayoutConstraint.Axis) {
        self.tabManager = tabManager
        self.axis = axis
        super.init(frame: .zero)
        clipsToBounds = true
        layer.cornerCurve = .continuous

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        // A tap on the status bar belongs to the terminal.
        scrollView.scrollsToTop = false
        addSubview(scrollView)

        press.minimumPressDuration = TabDragRules.pickUpDelay
        press.allowableMovement = TabDragRules.pickUpSlop
        press.addTarget(self, action: #selector(pressed))
        press.delegate = self
        scrollView.addGestureRecognizer(press)
        scrollView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        scrollView.addInteraction(UIDropInteraction(delegate: self))

        tabsDidChange(nil)
        tabChanges = tabManager.didChange.sink { [weak self] motion in self?.tabsDidChange(motion) }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Layout

    /// Everything along the strip is measured from its first tab on: from the right in a right-to-left row.
    private var isMirrored: Bool {
        axis == .horizontal && effectiveUserInterfaceLayoutDirection == .rightToLeft
    }

    private var chipLength: CGFloat {
        guard axis == .horizontal else { return TabChipView.cellSize.height }
        return TabDragRules.chipLength(
            available: bounds.width - Self.gap * 2,
            count: tabManager.tabs.count,
            spacing: Self.gap,
            minimum: Self.minimumWidth,
        )
    }

    private var step: CGFloat {
        chipLength + Self.gap
    }

    /// Of all the tabs, whether or not the strip has room for them.
    var contentLength: CGFloat {
        CGFloat(max(tabManager.tabs.count, 1)) * step + Self.gap
    }

    private var visibleLength: CGFloat {
        axis == .horizontal ? bounds.width : bounds.height
    }

    private func start(ofSlot slot: Int) -> CGFloat {
        Self.gap + CGFloat(slot) * step
    }

    private func along(_ point: CGPoint, length: CGFloat) -> CGFloat {
        if axis == .vertical {
            point.y
        } else if isMirrored {
            length - point.x
        } else {
            point.x
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, carried != nil {
            settle()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = axis == .horizontal ? bounds.height / 2 : DS.Radius.l
        // A press that ended without a word leaves no chip hanging off its slot.
        if carried != nil, press.state == .possible {
            settle()
        }
        let isResized = scrollView.frame.size != bounds.size
        layoutChips()
        if isResized, carried == nil {
            reveal(tabManager.activeTab)
        }
    }

    private func layoutChips() {
        // What a mirrored row has scrolled away lies left of it, and must stay as far away when the row grows.
        let scrolledPast = max(0, scrollView.contentSize.width - scrollView.bounds.maxX)
        scrollView.frame = bounds
        scrollView.contentSize = axis == .horizontal
            ? CGSize(width: max(contentLength, bounds.width), height: bounds.height)
            : CGSize(width: bounds.width, height: contentLength)
        if isMirrored {
            let x = max(0, scrollView.contentSize.width - bounds.width - scrolledPast)
            if x != scrollView.contentOffset.x {
                scrollView.contentOffset.x = x
            }
        }

        let tabs = tabManager.tabs
        let source = carried.flatMap { carried in tabs.firstIndex { $0.id == carried.tab.id } }
        for (index, tab) in tabs.enumerated() {
            guard let chip = chips[tab.id] else { continue }
            guard let carried, let source else {
                place(chip, at: start(ofSlot: index))
                continue
            }
            if index == source, !carried.leavesStrip {
                place(chip, at: carried.along)
            } else {
                // Leaving the strip, the chip waits in its own slot, where it is not cut off.
                let target = if case let .reorder(target) = carried.outcome {
                    target
                } else {
                    source
                }
                place(chip, at: start(ofSlot: TabDragRules.slot(of: index, whileCarrying: source, over: target)))
            }
        }
    }

    /// By center and bounds: a carried chip is scaled, and has no frame to set.
    private func place(_ chip: TabChipView, at start: CGFloat) {
        let size: CGSize
        let center: CGPoint
        if axis == .horizontal {
            size = CGSize(width: chipLength, height: max(0, bounds.height - Self.gap * 2))
            let middle = start + size.width / 2
            center = CGPoint(x: isMirrored ? scrollView.contentSize.width - middle : middle, y: bounds.midY)
        } else {
            size = CGSize(width: max(0, bounds.width - Self.gap * 2), height: chipLength)
            center = CGPoint(x: bounds.midX, y: start + size.height / 2)
        }
        chip.bounds = CGRect(origin: .zero, size: size)
        chip.center = center
        chip.layoutIfNeeded()
    }

    /// Scrolls just far enough to show all of a tab's chip.
    private func reveal(_ tab: TerminalTab?) {
        guard visibleLength > 0 else { return }
        if contentLength <= visibleLength {
            scrollView.contentOffset = .zero
        } else if let chip = tab.flatMap({ chips[$0.id] }) {
            scrollView.scrollRectToVisible(chip.frame.insetBy(dx: -Self.gap, dy: -Self.gap), animated: false)
        }
    }

    // MARK: - The window's tabs

    private func tabsDidChange(_ motion: TabMotion?) {
        let tabs = tabManager.tabs
        let shown = Set(chips.keys)
        let leaving = chips.filter { id, _ in !tabs.contains { $0.id == id } }.map(\.value)
        let arriving = tabs.filter { !shown.contains($0.id) }.map { TabChipView(tab: $0, in: tabManager, axis: axis) }
        for chip in leaving {
            chips[chip.tab.id] = nil
            // The others close up over it.
            scrollView.sendSubviewToBack(chip)
        }
        for chip in arriving {
            chips[chip.tab.id] = chip
            scrollView.addSubview(chip)
        }
        scrollView.accessibilityElements = tabs.compactMap { chips[$0.id] }
        for tab in tabs {
            chips[tab.id]?.setActive(tab.id == tabManager.activeTabID, isAlone: tabs.count == 1)
        }
        // Not for a tab that only left: a strip scrolled along to close several would jump back after each.
        let showsAnother = !arriving.isEmpty || shownActiveID != tabManager.activeTabID
            || contentLength <= visibleLength
        shownActiveID = tabManager.activeTabID

        // The tab ended under the finger.
        if let carried, chips[carried.tab.id] == nil {
            settle()
            press.isEnabled = false
            press.isEnabled = true
        }

        let revealActive = { [self] in
            if showsAnother, carried == nil {
                reveal(tabManager.activeTab)
            }
        }
        let remove = {
            for chip in leaving {
                chip.removeFromSuperview()
            }
        }
        // Tabs came or went under a carried one: the slot it is over is another now.
        defer { carry() }
        guard let motion else {
            layoutChips()
            remove()
            DS.animate(.smooth, revealActive)
            return
        }
        UIView.performWithoutAnimation {
            for chip in arriving {
                chip.alpha = 0
                if let index = tabs.firstIndex(where: { $0.id == chip.tab.id }) {
                    place(chip, at: start(ofSlot: index))
                }
            }
        }
        DS.animate(TabBars.spring(for: motion), { [self] in
            for chip in leaving {
                chip.alpha = 0
            }
            for chip in arriving {
                chip.alpha = 1
            }
            layoutChips()
            revealActive()
        }, completion: remove)
    }

    private func tab(at point: CGPoint) -> TerminalTab? {
        tabManager.tabs.first { tab in
            guard let chip = chips[tab.id] else { return false }
            return chip.frame.insetBy(dx: -Self.gap / 2, dy: -Self.gap / 2).contains(point)
        }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard let tab = tab(at: tap.location(in: scrollView)) else { return }
        tabManager.activate(tab)
    }

    // MARK: - Carrying a chip

    @objc private func pressed() {
        switch press.state {
        case .began: lift()
        case .changed: carry()
        case .ended: drop()
        default: settle()
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === press else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        // A mouse picks up with its first button only.
        return press.buttonMask.isDisjoint(with: [.secondary, .button(3)])
            && tab(at: press.location(in: scrollView)) != nil
    }

    private func lift() {
        let point = press.location(in: scrollView)
        let tabs = tabManager.tabs
        guard let tab = tab(at: point), let chip = chips[tab.id],
              let index = tabs.firstIndex(where: { $0.id == tab.id })
        else { return }
        let start = start(ofSlot: index)
        carried = Carried(
            tab: tab,
            grip: press.location(in: self),
            gripAlong: along(point, length: scrollView.contentSize.width),
            startAlong: start,
            along: start,
        )
        scrollView.bringSubviewToFront(chip)
        DS.animate(.snappy) { chip.outcome = .stay }
        let link = CADisplayLink(target: self, selector: #selector(scrollUnderCarriedChip))
        link.add(to: .main, forMode: .common)
        autoscroll?.invalidate()
        autoscroll = link
    }

    private func carry() {
        guard var carried, let chip = chips[carried.tab.id],
              let index = tabManager.tabs.firstIndex(where: { $0.id == carried.tab.id })
        else { return }
        let point = press.location(in: self)
        let travel = CGPoint(x: point.x - carried.grip.x, y: point.y - carried.grip.y)
        if !carried.isMoving {
            guard hypot(travel.x, travel.y) > TabDragRules.dragStart else { return }
            carried.isMoving = true
        }
        carried.along = carried.startAlong - carried.gripAlong
            + along(press.location(in: scrollView), length: scrollView.contentSize.width)

        let pull = axis == .horizontal ? travel.y : travel.x
        let tab = carried.tab
        carried.destination = otherWindow(at: press.location(in: nil))
            .flatMap { TabWindowMove.canMerge(tab) ? $0 : nil }
        let before = carried
        carried.outcome = TabDragRules.outcome(
            target: TabDragRules.targetIndex(
                from: index,
                offset: carried.along - start(ofSlot: index),
                step: step,
                count: tabManager.tabs.count,
            ),
            from: index,
            crossDistance: pull,
            isOverOtherWindow: carried.destination != nil,
            canMove: abs(pull) > TabDragRules.detachDistance && TabWindowMove.canMove(tab, in: tabManager),
        )
        self.carried = carried

        // Under the finger there is no animation; to its slot and back there is.
        let changesPlace = carried.leavesStrip != before.leavesStrip
        if !carried.leavesStrip, !changesPlace {
            place(chip, at: carried.along)
        }
        guard carried.outcome != before.outcome else { return }
        DS.animate(changesPlace ? .snappy : .smooth) { [self] in
            chip.outcome = carried.outcome
            layoutChips()
        }
    }

    private func drop() {
        guard let carried else { return settle() }
        // Picked up and put down again: a tap that took its time.
        guard carried.isMoving else {
            settle()
            if let chip = chips[carried.tab.id] {
                chip.tap(at: press.location(in: chip))
            }
            return
        }
        self.carried = nil
        switch carried.outcome {
        case .stay:
            break
        case let .reorder(target):
            let tabs = tabManager.tabs
            if tabs.indices.contains(target) {
                tabManager.moveTab(carried.tab, toSlotOf: tabs[target])
            }
        case .newWindow:
            TabWindowMove.moveToNewWindow(carried.tab, from: tabManager)
        case .joinWindow:
            if let destination = carried.destination {
                TabWindowMove.merge(.init(tab: carried.tab, window: tabManager), into: destination)
            }
        }
        settle(showing: carried.tab)
    }

    /// Every way a press ends comes through here, also one the system cut short, which moves no tab.
    private func settle(showing tab: TerminalTab? = nil) {
        autoscroll?.invalidate()
        autoscroll = nil
        let tab = tab ?? carried?.tab
        carried = nil
        DS.animate(.smooth) { [self] in
            for chip in chips.values {
                chip.outcome = nil
            }
            layoutChips()
            reveal(tab)
        }
    }

    /// A chip held at either end takes the strip along.
    @objc private func scrollUnderCarriedChip(_ link: CADisplayLink) {
        guard let carried, carried.isMoving, !carried.leavesStrip else { return }
        let speed = TabDragRules.autoscrollSpeed(
            at: along(press.location(in: self), length: bounds.width),
            length: visibleLength,
        )
        // Not for a chip merely picked up there and on its way back in.
        guard speed * (carried.along - carried.startAlong) > 0 else { return }
        let travel = speed * CGFloat(link.targetTimestamp - link.timestamp)
        var offset = scrollView.contentOffset
        if axis == .horizontal {
            let limit = scrollView.contentSize.width - bounds.width
            offset.x = min(max(offset.x + (isMirrored ? -travel : travel), 0), max(0, limit))
        } else {
            offset.y = min(max(offset.y + travel, 0), max(0, scrollView.contentSize.height - bounds.height))
        }
        guard offset != scrollView.contentOffset else { return }
        scrollView.contentOffset = offset
        carry()
    }

    /// The window a finger at `location` in this one has moved over, anywhere in it: the touch stays this window's, and
    /// a narrow window has no strip to aim at.
    private func otherWindow(at location: CGPoint) -> TabManager? {
        guard let window, !window.bounds.contains(location), let screen = window.windowScene?.screen else {
            return nil
        }
        let point = window.convert(location, to: screen.coordinateSpace)
        return TabWindowMove.otherWindows(than: tabManager).first { other in
            guard let scene = other.windowScene, scene.screen === screen,
                  scene.activationState == .foregroundActive,
                  let target = scene.windows.first(where: { $0 is TerminalWindow })
            else { return false }
            return target.bounds.contains(target.convert(point, from: screen.coordinateSpace))
        }
    }

    // MARK: - Drags from elsewhere

    private func hover(over tab: TerminalTab?) {
        guard hoveredTab !== tab else { return }
        if let hoveredTab {
            TabDragHover.leave(hoveredTab)
        }
        hoveredTab = tab
        if let tab {
            TabDragHover.enter(tab, in: tabManager)
        }
    }
}

extension TabChipsView: UIGestureRecognizerDelegate {
    /// The strip's scrolling and taps wait for the press to give up: a touch is one or the other from the start.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy other: UIGestureRecognizer,
    ) -> Bool {
        gestureRecognizer === press && other !== press && other.view?.isDescendant(of: scrollView) == true
    }
}

extension TabChipsView: UIDropInteractionDelegate {
    /// A tab takes the slot it is let go on. Anything else resting on a chip brings its tab forward, to be let go in
    /// the terminal.
    func dropInteraction(_: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        guard !Self.bringsTab(session) else {
            let isRefused = TabDragItem.outcome(of: session, in: tabManager) == .refuse
            return UIDropProposal(operation: isRefused ? .cancel : .move)
        }
        hover(over: tab(at: session.location(in: scrollView)))
        return UIDropProposal(operation: .cancel)
    }

    func dropInteraction(_: UIDropInteraction, sessionDidExit _: UIDropSession) {
        hover(over: nil)
    }

    func dropInteraction(_: UIDropInteraction, sessionDidEnd _: UIDropSession) {
        hover(over: nil)
    }

    func dropInteraction(_: UIDropInteraction, performDrop session: UIDropSession) {
        TabDragItem.drop(session, in: tabManager, inSlotOf: tab(at: session.location(in: scrollView)))
    }

    private static func bringsTab(_ session: UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: [TabItemType.type.identifier])
    }
}
