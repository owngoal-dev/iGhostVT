//
//  TabStripView.swift
//  iGhostVT
//

import Combine
import UIKit

/// The bar over the terminal at regular width: the tabs while the sidebar is closed, the active one's title while it
/// is open and lists them itself.
final class TabStripView: UIView {
    static let height: CGFloat = 56
    private static let controlSide: CGFloat = 40

    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let glass = GlassGroupView(spacing: DS.Padding.s)
    private let sidebarButton: BarButton
    private let newTabButton: BarButton
    private let moreButton: BarButton
    /// One piece of glass whatever it holds, so it never morphs between shapes.
    private let capsule = GlassView(shape: .capsule)
    private let chips: TabChipsView
    private let titleView = LabelGroupView()
    private let title = TabTitleLabel()
    private let subtitle = TabSubtitleLabel()
    private var showsSidebar: Bool
    private var subscriptions: Set<AnyCancellable> = []

    /// Clears the window controls or a rounded corner, which the sidebar does while it is open.
    var leadingInset: CGFloat = 0 {
        didSet {
            if leadingInset != oldValue {
                setNeedsLayout()
            }
        }
    }

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        self.interface = interface
        sidebarButton = TabBars.sidebarButton(interface, side: Self.controlSide)
        newTabButton = TabBars.newTabButton(tabManager, side: Self.controlSide)
        moreButton = TabBars.moreButton(tabManager, interface, side: Self.controlSide, includesNewTab: false)
        chips = TabChipsView(tabManager: tabManager, axis: .horizontal)
        showsSidebar = interface.showsSidebar
        super.init(frame: .zero)

        addSubview(glass)
        for view in [capsule, sidebarButton, newTabButton, moreButton] {
            glass.contentView.addSubview(view)
        }
        capsule.contentView.addSubview(chips)
        capsule.contentView.addSubview(titleView)
        buildTitle()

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

    private func buildTitle() {
        titleView.labels = [title, subtitle]
        titleView.addInteraction(UIContextMenuInteraction(delegate: self))
        let row = UIStackView(arrangedSubviews: [title, subtitle])
        row.spacing = DS.Padding.s
        row.alignment = .center
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        titleView.addSubview(row)
        // A long title gives way first, a long directory only down to half the capsule.
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: titleView.leadingAnchor, constant: DS.Padding.l),
            row.trailingAnchor.constraint(lessThanOrEqualTo: titleView.trailingAnchor, constant: -DS.Padding.l),
            row.centerYAnchor.constraint(equalTo: titleView.centerYAnchor),
            subtitle.widthAnchor.constraint(lessThanOrEqualTo: titleView.widthAnchor, multiplier: 0.5),
        ])
    }

    private func refresh(_ spring: DS.Spring?) {
        let hasTabs = !tabManager.tabs.isEmpty
        // With the last tab gone its title stays to fade out with the capsule.
        if let tab = tabManager.activeTab, tab !== title.tab {
            let change = { [self] in
                title.tab = tab
                subtitle.tab = tab
            }
            if showsSidebar, title.tab != nil, window != nil {
                UIView.transition(
                    with: titleView,
                    duration: 0.25,
                    options: [.transitionCrossDissolve, .allowUserInteraction],
                    animations: change,
                )
            } else {
                change()
            }
        }

        var shown: [UIView] = showsSidebar ? [titleView] : [sidebarButton, newTabButton, chips]
        if hasTabs {
            shown += [capsule, moreButton]
        }
        // The sidebar has the same button at its own edge: fading the two past each other shows a dark ring.
        sidebarButton.alpha = showsSidebar ? 0 : 1
        sidebarButton.isHidden = showsSidebar
        TabBars.show(shown, of: [newTabButton, capsule, moreButton, chips, titleView], spring) { [self] in
            setNeedsLayout()
            layoutIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        let side = Self.controlSide
        let gap = DS.Padding.s
        var start = gap + (showsSidebar ? 0 : leadingInset)
        func place(_ view: UIView, at x: CGFloat, width: CGFloat) {
            TabBars.place(view, at: CGRect(x: x, y: gap, width: width, height: side), in: bounds)
        }
        place(sidebarButton, at: start, width: side)
        place(newTabButton, at: start + side + gap, width: side)
        if !showsSidebar {
            start += (side + gap) * 2
        }
        let end = bounds.width - gap - side
        place(moreButton, at: end, width: side)
        place(capsule, at: start, width: max(side, end - gap - start))
        chips.frame = capsule.bounds
        titleView.frame = capsule.bounds
        titleView.layoutIfNeeded()
    }
}

extension TabStripView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _: UIContextMenuInteraction,
        configurationForMenuAtLocation _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let tab = tabManager.activeTab else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [tabManager, interface] _ in
            TabMenu.menu(for: tab, in: tabManager, interface: interface)
        }
    }

    func contextMenuInteraction(
        _: UIContextMenuInteraction,
        previewForHighlightingMenuWithConfiguration _: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        guard titleView.window != nil else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: titleView.bounds, cornerRadius: titleView.bounds.height / 2)
        return UITargetedPreview(view: titleView, parameters: parameters)
    }
}
