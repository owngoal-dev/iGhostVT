//
//  WindowInsets.swift
//  iGhostVT
//

import UIKit

extension UITraitCollection {
    /// The sidebar and a strip of tabs, or the phone's bottom bar. By the width alone: a large phone on its side and an
    /// unfolded Duo are as wide as an iPad, and a narrow iPad window is not.
    var usesRegularChrome: Bool {
        horizontalSizeClass == .regular
    }
}

/// What iPadOS 26's window buttons, or a rounded corner of the screen, take beyond the safe area.
struct WindowControlInsets: Equatable {
    var top: CGFloat = 0
    var leading: CGFloat = 0

    init() {}

    /// `view` has to fill its window.
    @MainActor
    init(of view: UIView) {
        #if !targetEnvironment(macCatalyst)
            guard #available(iOS 26.0, *), let window = view.window else { return }
            let vertical = view.directionalEdgeInsets(for: .safeArea(cornerAdaptation: .vertical))
            let horizontal = view.directionalEdgeInsets(for: .safeArea(cornerAdaptation: .horizontal))
            let safeArea = window.safeAreaInsets
            // Leading from leading, not from left: right to left the difference would read as window buttons.
            let safeLeading = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? safeArea.right : safeArea.left
            top = max(0, vertical.top - safeArea.top)
            leading = max(0, horizontal.leading - safeLeading)
        #endif
    }
}

extension UIWindow {
    /// The status bar runs across the top of this window, rather than over a corner of it.
    var isCrossedByStatusBar: Bool {
        guard let windowScene, let frame = windowScene.statusBarManager?.statusBarFrame, !frame.isEmpty else {
            return false
        }
        let overlap = convert(frame, from: windowScene.coordinateSpace).intersection(bounds)
        return !overlap.isNull && overlap.minY <= 0 && overlap.maxY <= safeAreaInsets.top
            && overlap.width >= bounds.width / 2
    }
}

extension UIView {
    /// What the system leaves a bar as high as the top strip beside the status bar. This view has to fill its window.
    var topBarInsets: TopBarInsets? {
        #if targetEnvironment(macCatalyst)
            return nil
        #else
            guard #available(iOS 27.1, *), traitCollection.userInterfaceIdiom == .phone else { return nil }
            let insets = edgeInsets(for: .bar(onEdge: UIRectEdge.top, extent: PaneLayout.topStripHeight))
            return TopBarInsets(top: insets.top, left: insets.left, right: insets.right)
        #endif
    }
}
