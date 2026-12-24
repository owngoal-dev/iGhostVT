//
//  BottomBarView.swift
//  iGhostVT
//

import Combine
import UIKit

/// The floating bar at compact width: the active tab's title, ⋯ and the overview, or + and the settings with no tab.
final class BottomBarView: UIView {
    static let height: CGFloat = 52
    private static let controlSide: CGFloat = 44

    private let tabManager: TabManager
    private let glass = GlassGroupView(spacing: DS.Padding.m)
    private let capsule = GlassView(shape: .capsule, isInteractive: true)
    private let titles: TitleSwipeView
    private let moreButton: BarButton
    private let switcherButton: BarButton
    private let newTabButton: BarButton
    private let settingsButton: BarButton
    private let countBadge = CountBadgeView()
    /// How far the terminal's last column ends from its right edge; the bar ends there too.
    private var gridTrailing: CGFloat = 0
    private var gridChanges: AnyCancellable?
    private weak var measuredTab: TerminalTab?
    private var tabChanges: AnyCancellable?

    init(tabManager: TabManager, interface: WindowInterfaceState) {
        self.tabManager = tabManager
        let side = Self.controlSide
        titles = TitleSwipeView(tabManager: tabManager)
        moreButton = TabBars.moreButton(tabManager, interface, side: side, includesNewTab: true)
        switcherButton = BarButton(symbol: "square.on.square", label: String(localized: "Show All Tabs"), side: side)
        newTabButton = TabBars.newTabButton(tabManager, side: side)
        settingsButton = BarButton(symbol: "gearshape", label: String(localized: "Settings"), side: side)
        super.init(frame: .zero)

        switcherButton.addAction(UIAction { [weak interface] _ in interface?.openSwitcher() }, for: .touchUpInside)
        settingsButton.addAction(
            UIAction { [weak interface] _ in interface?.showsSettingsSheet = true },
            for: .touchUpInside,
        )
        addSubview(glass)
        capsule.contentView.addSubview(titles)
        for view in [capsule, moreButton, switcherButton, newTabButton, settingsButton] {
            glass.contentView.addSubview(view)
        }
        // Outside the glass, which is drawn over everything in its container.
        addSubview(countBadge)

        refresh(nil)
        tabChanges = tabManager.didChange.sink { [weak self] motion in
            self?.refresh(motion.map(TabBars.spring(for:)))
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func refresh(_ spring: DS.Spring?) {
        let tabs = tabManager.tabs
        titles.refresh(spring)
        switcherButton.accessibilityValue = tabManager.tabCountText
        if tabs.count > 1 {
            countBadge.count = tabs.count
        }
        measureGrid()

        var shown: [UIView] = tabs.isEmpty
            ? [newTabButton, settingsButton]
            : [capsule, moreButton, switcherButton]
        if tabs.count > 1 {
            shown.append(countBadge)
        }
        TabBars.show(
            shown,
            of: [capsule, moreButton, switcherButton, newTabButton, settingsButton, countBadge],
            spring,
        ) { [self] in
            setNeedsLayout()
            layoutIfNeeded()
        }
    }

    private func measureGrid() {
        guard let tab = tabManager.activeTab else {
            measuredTab = nil
            gridChanges = nil
            gridTrailing = 0
            return
        }
        guard tab !== measuredTab else { return }
        measuredTab = tab
        let overridesPadding = GhosttyAppConfiguration.overridesColumnPadding(in: tab.customConfiguration)
        gridChanges = tab.terminal.$surfaceSize.sink { [weak self] size in
            guard let self else { return }
            let trailing = size.map {
                PaneLayout.gridTrailing(
                    widthPixels: $0.widthPixels,
                    columns: $0.columns,
                    cellWidthPixels: $0.cellWidthPixels,
                    scale: traitCollection.displayScale,
                    overridesColumnPadding: overridesPadding,
                )
            } ?? 0
            guard trailing != gridTrailing else { return }
            gridTrailing = trailing
            setNeedsLayout()
        }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        // The count's size follows the text size.
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        let side = Self.controlSide
        let gap = DS.Padding.m
        // The leftover of the grid is on the right in every language.
        let row = CGRect(
            x: DS.Padding.l,
            y: DS.Padding.s,
            width: max(0, bounds.width - DS.Padding.l * 2 - gridTrailing),
            height: side,
        )
        func place(_ view: UIView, at x: CGFloat, width: CGFloat) {
            TabBars.place(view, at: CGRect(x: x, y: row.minY, width: width, height: side), in: row)
        }
        place(switcherButton, at: row.maxX - side, width: side)
        place(moreButton, at: row.maxX - side * 2 - gap, width: side)
        place(capsule, at: row.minX, width: max(side, row.width - (side + gap) * 2))
        titles.frame = capsule.bounds
        titles.layoutIfNeeded()

        place(newTabButton, at: row.midX - gap / 2 - side, width: side)
        place(settingsButton, at: row.midX + gap / 2, width: side)

        let badge = countBadge.fittingSize
        let corner = switcherButton.frame
        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        countBadge.frame = CGRect(
            x: isRightToLeft ? corner.minX - 2 : corner.maxX + 2 - badge.width,
            y: corner.minY + 2,
            width: badge.width,
            height: badge.height,
        )
    }
}

/// How many tabs there are, on the button that shows them all. VoiceOver has it as that button's value.
private final class CountBadgeView: UIView {
    private let circle = UIView()
    private let label = StyledLabel(.captionEmphasis, color: .white)

    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            label.text = "\(count)"
            superview?.setNeedsLayout()
        }
    }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        label.textAlignment = .center
        circle.backgroundColor = tintColor
        addSubview(circle)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingSize: CGSize {
        let size = label.intrinsicContentSize
        return CGSize(width: size.width + DS.Padding.xs * 2, height: size.height + DS.Padding.xs * 2)
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        circle.backgroundColor = tintColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
        let side = min(bounds.width, bounds.height)
        circle.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        circle.layer.cornerRadius = side / 2
    }
}
