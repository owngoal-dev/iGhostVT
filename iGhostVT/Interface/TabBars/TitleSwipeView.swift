//
//  TitleSwipeView.swift
//  iGhostVT
//

import Combine
import UIKit

/// The active tab's title on the phone. Dragged sideways it brings the neighboring tab's in, and switches to it.
final class TitleSwipeView: UIView {
    private let tabManager: TabManager
    private let pan = UIPanGestureRecognizer()
    private var pages: [TerminalTab.ID: TitlePage] = [:]
    /// How far the titles are from their places, in reading order: the tab before comes in at more than zero.
    private var offset: CGFloat = 0

    init(tabManager: TabManager) {
        self.tabManager = tabManager
        super.init(frame: .zero)
        clipsToBounds = true
        layer.cornerCurve = .continuous
        pan.addTarget(self, action: #selector(panned))
        addGestureRecognizer(pan)
        refresh(nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var activeIndex: Int? {
        tabManager.tabs.firstIndex { $0.id == tabManager.activeTabID }
    }

    private func hasNeighbor(toward travel: CGFloat) -> Bool {
        guard let activeIndex else { return false }
        return tabManager.tabs.indices.contains(activeIndex + (travel < 0 ? 1 : -1))
    }

    /// Keeps the active tab's title and its neighbors' at hand. With no tab left the last title stays, to fade out with
    /// the bar.
    func refresh(_ spring: DS.Spring?) {
        guard let activeIndex else { return }
        let tabs = tabManager.tabs
        let near = tabs[max(0, activeIndex - 1) ... min(tabs.count - 1, activeIndex + 1)]
        let leaving = pages.filter { id, _ in !near.contains { $0.id == id } }.map(\.value)
        pages = pages.filter { id, _ in near.contains { $0.id == id } }
        var arriving: [TitlePage] = []
        for tab in near {
            guard pages[tab.id] == nil else { continue }
            let page = TitlePage(tab: tab)
            pages[tab.id] = page
            addSubview(page)
            arriving.append(page)
        }
        guard let spring else {
            leaving.forEach { $0.removeFromSuperview() }
            placePages()
            return
        }
        UIView.performWithoutAnimation {
            placePages(arriving)
            arriving.forEach { $0.alpha = 0 }
        }
        DS.animate(spring) { [self] in
            leaving.forEach { $0.alpha = 0 }
            arriving.forEach { $0.alpha = 1 }
            placePages()
        } completion: {
            leaving.forEach { $0.removeFromSuperview() }
        }
    }

    private func placePages(_ only: [TitlePage]? = nil) {
        guard let activeIndex else { return }
        for (index, tab) in tabManager.tabs.enumerated() {
            guard let page = pages[tab.id], only?.contains(page) ?? true else { continue }
            let x = offset + CGFloat(index - activeIndex) * bounds.width
            page.frame = CGRect(x: x * readingDirection, y: 0, width: bounds.width, height: bounds.height)
            page.layoutIfNeeded()
            page.isAccessibilityElement = index == activeIndex
            // A view that is no element still offers the labels in it.
            page.accessibilityElementsHidden = index != activeIndex
        }
    }

    private var readingDirection: CGFloat {
        effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        // A drag the system took away without a word leaves no title half out of the capsule.
        if pan.state == .possible {
            offset = 0
        }
        placePages()
    }

    // MARK: - The drag

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pan else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        let travel = pan.translation(in: self)
        return abs(travel.x) > abs(travel.y)
    }

    @objc private func panned() {
        let travel = pan.translation(in: self).x * readingDirection
        switch pan.state {
        case .began, .changed:
            offset = TabDragRules.titleOffset(
                translation: travel,
                width: bounds.width,
                hasNeighbor: hasNeighbor(toward: travel),
            )
            placePages()
        case .ended:
            // Where a quarter of a second at this speed would take it.
            let predicted = travel + pan.velocity(in: self).x * readingDirection / 4
            if TabDragRules.commitsTitleSwipe(
                translation: travel,
                predicted: predicted,
                width: bounds.width,
                hasNeighbor: hasNeighbor(toward: travel),
            ) {
                let step = travel < 0 ? 1 : -1
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                // The titles are placed from the active tab: the same places, counted from the one coming in.
                offset += CGFloat(step) * bounds.width
                tabManager.activateAdjacentTab(offset: step)
            }
            settle()
        default:
            settle()
        }
    }

    private func settle() {
        DS.animate(.snappy) { [self] in
            offset = 0
            placePages()
        }
    }
}

private final class TitlePage: LabelGroupView {
    init(tab: TerminalTab) {
        super.init(frame: .zero)
        let badge = TabLockBadgeView()
        let title = TabTitleLabel()
        title.tab = tab
        labels = [badge, title]
        accessibilityTraits = .staticText
        lockChanges = tab.attributes.$lock.sink { [weak badge] in badge?.lock = $0 }

        let row = UIStackView(arrangedSubviews: labels)
        row.spacing = DS.Padding.s
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: centerXAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: DS.Padding.l),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -DS.Padding.l),
        ])
    }

    private var lockChanges: AnyCancellable?
}
