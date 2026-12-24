//
//  SideStripView.swift
//  iGhostVT
//

import Combine
import UIKit

/// The top strip stood on end, in the column an unfolded Duo keeps beside the window for the status bar. The terminal
/// has the top strip's height back. With the sidebar open only ⋯ is left: the rest is in there.
final class SideStripView: UIView {
    /// Where the column is free, from the window's top: the time, the signal and the battery end at about 95.
    static let topReserve: CGFloat = 104
    private static let controlSide: CGFloat = 40
    /// A cell, and the same gap around the cells as between them.
    private static let stripWidth: CGFloat = TabChipView.cellSize.width + DS.Padding.xs * 2

    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let glass = GlassGroupView(spacing: DS.Padding.s)
    private let sidebarButton: BarButton
    private let newTabButton: BarButton
    private let moreButton: BarButton
    private let strip = GlassView(shape: .rounded(DS.Radius.l))
    private let chips: TabChipsView
    private var showsSidebar: Bool
    private var subscriptions: Set<AnyCancellable> = []

    /// What the keyboard, the key bar or the margin takes at the bottom.
    var bottomInset: CGFloat = 0 {
        didSet {
            if bottomInset != oldValue {
                refresh(.keyboard)
            }
        }
    }

    private var laidOutSize = CGSize.zero

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        sidebarButton = TabBars.sidebarButton(interface, side: Self.controlSide)
        newTabButton = TabBars.newTabButton(tabManager, side: Self.controlSide)
        moreButton = TabBars.moreButton(tabManager, interface, side: Self.controlSide, includesNewTab: false)
        chips = TabChipsView(tabManager: tabManager, axis: .vertical)
        showsSidebar = interface.showsSidebar
        super.init(frame: .zero)

        addSubview(glass)
        for view in [strip, sidebarButton, newTabButton, moreButton] {
            glass.contentView.addSubview(view)
        }
        strip.contentView.addSubview(chips)

        refresh(nil)
        tabManager.didChange
            .sink { [weak self] motion in self?.refresh(motion.map(TabBars.spring(for:))) }
            .store(in: &subscriptions)
        interface.$sidebar.map(\.showsSidebar).removeDuplicates().dropFirst()
            .sink { [weak self] showsSidebar in
                self?.showsSidebar = showsSidebar
                self?.refresh(.smooth)
            }
            .store(in: &subscriptions)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var plan: SideStripRules.Plan {
        SideStripRules.plan(
            length: bounds.height - bottomInset - Self.topReserve,
            buttonSide: Self.controlSide,
            gap: DS.Padding.s,
            oneTab: TabChipView.cellSize.height + DS.Padding.xs * 2,
        )
    }

    private func refresh(_ spring: DS.Spring?) {
        showWhatFits(spring) { [self] in
            setNeedsLayout()
            layoutIfNeeded()
        }
    }

    private func showWhatFits(_ spring: DS.Spring?, alongside layout: @escaping () -> Void) {
        let hasTabs = !tabManager.tabs.isEmpty
        let plan = plan
        let buttons = showsSidebar ? 0 : hasTabs ? plan.leadingButtons : 2
        var shown: [UIView] = []
        if hasTabs {
            shown.append(moreButton)
        }
        if hasTabs, !showsSidebar, plan.tabsLength != nil {
            shown.append(strip)
        }
        if buttons > 1 {
            shown.append(newTabButton)
        }
        // ⋯ may be on its way to this one's place.
        sidebarButton.isHidden = buttons == 0
        TabBars.show(shown, of: [newTabButton, strip, moreButton], spring, alongside: layout)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if laidOutSize != bounds.size {
            laidOutSize = bounds.size
            showWhatFits(nil) {}
        }
        glass.frame = bounds
        let side = Self.controlSide
        let gap = DS.Padding.s
        let plan = plan
        func place(_ view: UIView, y: CGFloat, width: CGFloat, height: CGFloat) {
            view.frame = CGRect(x: bounds.midX - width / 2, y: y, width: width, height: height)
        }
        let top = Self.topReserve
        place(sidebarButton, y: top, width: side, height: side)
        place(newTabButton, y: top + side + gap, width: side, height: side)
        // ⋯ follows the last tab until the column is full, and then keeps its place while the tabs scroll.
        let tabsTop = top + CGFloat(plan.leadingButtons) * (side + gap)
        let height = plan.tabsLength.map { min(chips.contentLength, $0) }
        place(
            strip,
            y: tabsTop,
            width: max(0, min(Self.stripWidth, bounds.width - DS.Padding.xs * 2)),
            height: height ?? chips.contentLength,
        )
        chips.frame = strip.bounds
        place(moreButton, y: showsSidebar ? top : tabsTop + (height.map { $0 + gap } ?? 0), width: side, height: side)
    }
}
