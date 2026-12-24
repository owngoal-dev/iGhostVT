//
//  TabBars.swift
//  iGhostVT
//

import UIKit

/// What the phone's bottom bar, the top strip and the Duo's side strip have in common.
@MainActor
enum TabBars {
    static func sidebarButton(_ interface: WindowInterfaceState, side: CGFloat) -> BarButton {
        let button = BarButton(
            symbol: "sidebar.leading",
            label: String(localized: "Toggle Sidebar"),
            side: side,
        )
        button.addAction(UIAction { [weak interface] _ in interface?.showsSidebar.toggle() }, for: .touchUpInside)
        return button
    }

    static func newTabButton(_ tabManager: TabManager, side: CGFloat) -> BarButton {
        let button = BarButton(symbol: "plus", label: String(localized: "New Tab"), side: side)
        NewTabControl.attach(to: button, tabManager: tabManager, onOpen: {})
        return button
    }

    /// `includesNewTab` where no + is on screen.
    static func moreButton(
        _ tabManager: TabManager,
        _ interface: WindowInterfaceState,
        side: CGFloat,
        includesNewTab: Bool,
    ) -> BarButton {
        let button = BarButton(symbol: "ellipsis", label: String(localized: "Tab Menu"), side: side)
        button.menu = TabMenu.moreMenu(in: tabManager, interface: interface, includesNewTab: includesNewTab)
        button.showsMenuAsPrimaryAction = true
        return button
    }

    static func spring(for motion: TabMotion) -> DS.Spring {
        switch motion {
        case .structure: .structure
        case .smooth: .smooth
        }
    }

    /// `rect` is laid out left to right inside `container`; in a right-to-left layout it is mirrored there.
    static func place(_ view: UIView, at rect: CGRect, in container: CGRect) {
        var rect = rect
        if view.effectiveUserInterfaceLayoutDirection == .rightToLeft {
            rect.origin.x = container.minX + container.maxX - rect.maxX
        }
        view.frame = rect
    }

    /// Fades between sets of controls, each staying where it is, while `layout` moves the rest.
    static func show(
        _ shown: [UIView],
        of all: [UIView],
        _ spring: DS.Spring?,
        alongside layout: @escaping () -> Void = {},
    ) {
        for view in shown where view.isHidden {
            view.alpha = 0
            view.isHidden = false
        }
        let changes = {
            for view in all {
                view.alpha = shown.contains(view) ? 1 : 0
            }
            layout()
        }
        // By the opacity asked for last: another swap may have begun before this one ended.
        let settle = {
            for view in all where view.alpha == 0 {
                view.isHidden = true
            }
        }
        guard let spring else {
            changes()
            settle()
            return
        }
        DS.animate(spring, changes, completion: settle)
    }
}

/// Labels VoiceOver reads as one stop. They are asked at that moment: a retitle has nothing to keep in step here.
class LabelGroupView: UIView {
    var labels: [UIView] = []
    /// Set where a double tap does something.
    var onActivate: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var accessibilityLabel: String? {
        get {
            labels.filter { !$0.isHidden }
                .compactMap { ($0 as? UILabel)?.text ?? $0.accessibilityLabel }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
        }
        set {}
    }

    override var accessibilityValue: String? {
        get { labels.lazy.compactMap(\.accessibilityValue).first }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return super.accessibilityActivate() }
        onActivate()
        return true
    }
}
