//
//  PaneHostView.swift
//  iGhostVT
//

import AppKit
import Combine

/// Every tab's terminal, all the same size, one of them visible. A terminal is mounted when its tab appears and stays
/// until the tab leaves the window: without a view its output would be dropped.
final class PaneHostView: NSView {
    private let tabManager: TabManager
    private let focus: FocusKeeper
    private let empty = EmptyTabsView()
    private var panes: [UUID: TerminalPaneView] = [:]
    private var active: TerminalPaneView?
    private var subscriptions: Set<AnyCancellable> = []

    init(tabManager: TabManager, focus: FocusKeeper) {
        self.tabManager = tabManager
        self.focus = focus
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(empty)
        tabManager.didChange.sink { [weak self] motion in
            self?.update(motion)
        }.store(in: &subscriptions)
        tabManager.$closeRequest.sink { [weak self] request in
            guard let self else { return }
            for pane in panes.values {
                pane.isAwaitingClose = pane.tab === request
            }
        }.store(in: &subscriptions)
        update(nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool {
        true
    }

    override func resizeSubviews(withOldSize _: NSSize) {
        for view in subviews {
            view.frame = bounds
        }
    }

    private func update(_ motion: TabMotion?) {
        let tabs = tabManager.tabs
        let open = Set(tabs.map(\.id))
        let leaving = panes.filter { !open.contains($0.key) }
        if motion != nil, let active, leaving[active.tab.id] != nil, let picture = active.picture() {
            playExit(of: picture)
        }
        var arrived: Set<UUID> = []
        for tab in tabs where panes[tab.id] == nil {
            mount(tab)
            arrived.insert(tab.id)
        }
        let previous = active
        let next = tabManager.activeTabID.flatMap { panes[$0] }
        if next !== previous {
            active = next
            next?.isHidden = false
            if motion != nil, let next, arrived.contains(next.tab.id) {
                fadeIn(next)
            }
            next?.isActive = true
        }
        // With both still there: a view that is hidden or removed while it has the keyboard drops it anywhere.
        focus.update()
        if next !== previous {
            previous?.isActive = false
            previous?.isHidden = true
        }
        for (id, pane) in leaving {
            pane.removeFromSuperview()
            panes[id] = nil
        }
        showEmpty(tabs.isEmpty, animated: motion != nil)
    }

    private func mount(_ tab: TerminalTab) {
        let pane = TerminalPaneView(
            tab: tab,
            onCloseTab: { [weak tabManager, weak tab] in
                guard let tabManager, let tab else { return }
                tabManager.requestClose(tab, from: .statusCard)
            },
            onFocusChange: { [weak focus] in focus?.update() },
        )
        pane.isAwaitingClose = tabManager.closeRequest === tab
        pane.frame = bounds
        addSubview(pane, positioned: .below, relativeTo: nil)
        panes[tab.id] = pane
    }

    private func showEmpty(_ isEmpty: Bool, animated: Bool) {
        guard empty.isHidden == isEmpty else { return }
        empty.isHidden = !isEmpty
        if isEmpty, animated {
            fadeIn(empty)
        }
    }

    private func fadeIn(_ view: NSView) {
        view.alphaValue = 0
        DS.animate(.structure) { view.alphaValue = 1 }
    }

    // MARK: - A tab going away

    /// The session is closed by now and its view goes with it: what is left to shrink and fade is a picture.
    private func playExit(of picture: NSImage) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let view = ExitingPaneView(picture: picture, frame: bounds)
        addSubview(view)
        view.play()
    }
}

private final class ExitingPaneView: NSView {
    private let picture = CALayer()

    init(picture image: NSImage, frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        picture.contents = image
        picture.frame = CGRect(origin: .zero, size: frame.size)
        layer?.addSublayer(picture)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    func play() {
        let spring = DS.Spring.structure
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        }
        for (keyPath, from, to) in [("transform.scale", 1, 0.92), ("opacity", 1, 0)] {
            let animation = CASpringAnimation(keyPath: keyPath)
            animation.mass = spring.mass
            animation.stiffness = spring.stiffness
            animation.damping = spring.damping
            animation.duration = animation.settlingDuration
            animation.fromValue = from
            animation.toValue = to
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
            picture.add(animation, forKey: keyPath)
        }
        CATransaction.commit()
    }
}
