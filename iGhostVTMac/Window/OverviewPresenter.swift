//
//  OverviewPresenter.swift
//  iGhostVT
//

import AppKit

/// Slides the tab overview up over a window's content, and down again.
@MainActor
final class OverviewPresenter {
    /// False from the moment the overview begins to leave.
    private(set) var isShowing = false

    private let tabManager: TabManager
    private let interface: WindowInterfaceState
    private let focus: FocusKeeper
    /// What the overview covers, and its parent.
    private let covered: NSView
    private let slide = ViewSlide()
    private var cover: NSView?
    private var actions: [() -> Void] = []

    init(tabManager: TabManager, interface: WindowInterfaceState, focus: FocusKeeper, covering covered: NSView) {
        self.tabManager = tabManager
        self.interface = interface
        self.focus = focus
        self.covered = covered
    }

    func open() {
        guard !isShowing, let parent = covered.superview else { return }
        slide.finish()
        isShowing = true
        tabManager.capturePreviews()
        let overview = TabOverviewView(tabManager: tabManager, interface: interface) { [weak self] in
            self?.close(then: nil)
        }
        let cover = OverviewCover(frame: parent.bounds)
        overview.frame = cover.bounds
        for view in [cover, overview] {
            view.autoresizingMask = [.width, .height]
        }
        cover.addSubview(overview)
        parent.addSubview(cover, positioned: .above, relativeTo: covered)
        self.cover = cover
        covered.setAccessibilityHidden(true)
        focus.giveKeyboard(to: overview)
        overview.layoutSubtreeIfNeeded()
        slide.run([.init(view: cover, from: CGSize(width: 0, height: parent.bounds.height))])
    }

    func close(then action: (() -> Void)?) {
        if let action {
            actions.append(action)
        }
        guard isShowing, let cover else {
            if cover == nil {
                runActions()
            }
            return
        }
        isShowing = false
        covered.setAccessibilityHidden(false)
        // Typing right after Done is for the terminal, not for a view on its way out.
        focus.update()
        slide.run([.init(view: cover, to: CGSize(width: 0, height: cover.bounds.height))]) { [weak self] in
            cover.removeFromSuperview()
            self?.cover = nil
            self?.runActions()
        }
    }

    private func runActions() {
        let ready = actions
        actions = []
        ready.forEach { $0() }
    }
}

/// Holds the overview, and the arrow over all of it: AppKit goes on showing the cursors of covered views, the terminal's
/// I-beam and the sidebar's resize cursor, wherever nothing above them has one.
private final class OverviewCover: NSView {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}
