//
//  TerminalPaneView.swift
//  iGhostVT
//

import Combine
import UIKit

/// One tab's terminal, with its status card and lock hint. It stays in the window as long as the tab does, hidden while
/// another is in front: out of a window the engine keeps only 1 MiB of what a terminal prints, and its scrollback goes.
final class TerminalPaneView: UIView {
    let tab: TerminalTab
    let terminal: LockableTerminalView

    /// The new status of the shell, once it is stored. Not sent for the one the tab came with.
    var onStatusChange: ((TerminalSessionStore.Status) -> Void)?
    /// Once the new lock is stored: whoever moves the focus next asks for it.
    var onLockChange: (() -> Void)?
    /// Whether the terminal takes the focus the find bar had.
    var onFindDismiss: ((Bool) -> Void)?
    /// The rows this pane has are not the ones it had.
    var onRowsChange: (() -> Void)?

    private let status: SessionStatusView
    private let lockHint = LockHintView()
    private lazy var lockHintTop = lockHint.topAnchor.constraint(equalTo: topAnchor)
    private var layout: PaneLayout?
    private var cellHeightPixels: UInt32 = 0
    private var cancellables: Set<AnyCancellable> = []

    init(tab: TerminalTab, onCloseTab: @escaping () -> Void) {
        self.tab = tab
        terminal = tab.mountedTerminalView()
        status = SessionStatusView(tab: tab, onCloseTab: onCloseTab)
        super.init(frame: .zero)
        for view in [terminal, status, lockHint] {
            addSubview(view)
        }
        lockHint.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            lockHintTop,
            lockHint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DS.Padding.m),
        ])
        isHidden = true
        accessibilityElementsHidden = true
        status.isActive = false
        tab.search.setSurfaceActive(false)
        showTheme()
        observe()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func observe() {
        tab.terminal.$surfaceSize
            .sink { [weak self] size in self?.cellHeightDidChange(size?.cellHeightPixels ?? 0) }
            .store(in: &cancellables)
        tab.attributes.$lock
            .dropFirst()
            .sink { [weak self] lock in self?.lockHint.announce(lock) }
            .store(in: &cancellables)
        tab.lockedTouches
            .sink { [weak self] in
                guard let self, isFront, let lock = tab.attributes.lock else { return }
                lockHint.announce(lock)
            }
            .store(in: &cancellables)
        // Both are published before they are stored, and what follows reads them back from the tab.
        tab.attributes.$lock
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] lock in
                #if !targetEnvironment(macCatalyst)
                    if lock != nil {
                        self?.tab.composer.dismiss()
                    }
                #endif
                self?.onLockChange?()
            }
            .store(in: &cancellables)
        tab.store.$status
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in self?.statusDidChange(status) }
            .store(in: &cancellables)
        tab.search.dismissals
            .sink { [weak self] terminalTakesFocus in self?.onFindDismiss?(terminalTakesFocus) }
            .store(in: &cancellables)
    }

    /// Not the terminal, which picks its theme by the window's light or dark.
    func showTheme() {
        for view in [status, lockHint] {
            view.followThemeLook(traitCollection)
        }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) {
            showTheme()
        }
    }

    private func statusDidChange(_ status: TerminalSessionStore.Status) {
        switch status {
        case .failed, .elsewhere:
            tab.search.dismiss()
            #if !targetEnvironment(macCatalyst)
                tab.composer.dismiss()
            #endif
        case .idle, .connecting, .connected: break
        }
        onStatusChange?(status)
    }

    // MARK: - In Front and Behind

    /// Shows or hides the pane without touching the first responder; the terminal behind stays in the window.
    private(set) var isFront = false

    func setFront(_ isFront: Bool) {
        guard isFront != self.isFront else { return }
        self.isFront = isFront
        isHidden = !isFront
        accessibilityElementsHidden = !isFront
        status.isActive = isFront
        tab.search.setSurfaceActive(isFront)
    }

    var isAwaitingClose: Bool {
        get { status.isAwaitingClose }
        set { status.isAwaitingClose = newValue }
    }

    /// Settings is out of the way: a status card is to answer Return again.
    func settingsDidClose() {
        status.reclaimFirstResponder()
    }

    // MARK: - Layout

    /// The pane fills the terminal column, which a status card dims; the terminal takes its own part of it.
    func place(_ layout: PaneLayout) {
        self.layout = layout
        frame = layout.column
        status.frame = bounds
        status.isCompact = layout.placement == .bottomBar
        status.contentInsets = UIEdgeInsets(
            top: layout.terminalArea.minY,
            left: 0,
            // A long message lies over the terminal, and is not to cover how its own upload is going.
            bottom: layout.column.maxY - min(layout.terminalArea.maxY, layout.composer?.minY ?? .infinity),
            right: 0,
        )
        lockHintTop.constant = layout.terminalArea.minY + DS.Padding.m
        placeTerminal(in: layout)
    }

    /// By this terminal's own font and configuration: another tab's would leave a part of a row under the last one, and
    /// resize every shell on each switch between the two.
    private func placeTerminal(in layout: PaneLayout) {
        let area = layout.terminalArea
        let insets = PaneLayout.gridInsets(
            height: area.height,
            gap: layout.bottomGap,
            scale: pixelScale,
            cellHeightPixels: cellHeightPixels,
            overridesRowPadding: GhosttyAppConfiguration.overridesRowPadding(in: tab.customConfiguration),
        )
        let frame = CGRect(
            x: 0,
            y: area.minY + insets.top,
            width: area.width,
            height: max(0, area.height - insets.top - insets.bottom),
        )
        guard terminal.frame != frame else { return }
        terminal.frame = frame
        terminal.layoutIfNeeded()
        onRowsChange?()
    }

    private func cellHeightDidChange(_ pixels: UInt32) {
        guard pixels != cellHeightPixels else { return }
        cellHeightPixels = pixels
        guard let layout else { return }
        UIView.performWithoutAnimation { placeTerminal(in: layout) }
    }

    /// The engine measures cells in the screen's own pixels, which Display Zoom keeps apart from `displayScale`.
    private var pixelScale: CGFloat {
        window?.windowScene?.screen.nativeScale ?? traitCollection.displayScale
    }

    // MARK: - Selection Handles

    /// Whether `point`, in this pane, may be on one of the handles of the terminal's selection. The library keeps the
    /// handles to itself, so this goes by where the selection starts and ends.
    func hasSelectionHandle(near point: CGPoint) -> Bool {
        guard let region = tab.terminal.selectionRegion, let size = tab.terminal.surfaceSize else { return false }
        let point = convert(point, to: terminal)
        let cell = CGSize(
            width: CGFloat(size.cellWidthPixels) / pixelScale,
            height: CGFloat(size.cellHeightPixels) / pixelScale,
        )
        let start = CGPoint(
            x: CGFloat(region.topLeft.column) * cell.width,
            y: CGFloat(region.topLeft.row) * cell.height,
        )
        let end = CGPoint(
            x: CGFloat(region.bottomRight.column + 1) * cell.width,
            y: CGFloat(region.bottomRight.row + 1) * cell.height,
        )
        return [start, end].contains { hypot($0.x - point.x, $0.y - point.y) <= 44 }
    }

    // MARK: - Checks

    /// The rows the engine has against the ones this pane has room for. A terminal was seen to keep an old height
    /// without anything to show where the change was lost; the log now says, and the terminal is measured once more.
    func checkRows(keyboard: KeyboardCover) {
        let custom = tab.customConfiguration
        guard let size = tab.terminal.surfaceSize, !GhosttyAppConfiguration.overridesRowPadding(in: custom) else {
            return
        }
        let expected = PaneLayout.rows(
            height: terminal.bounds.height,
            scale: pixelScale,
            cellHeightPixels: size.cellHeightPixels,
        )
        // Too short for two rows, the engine keeps what it likes.
        guard expected > 1, expected != Int(size.rows) else { return }
        AppLog.warning(
            .session,
            "tab \(tab.id) has \(size.rows) rows (\(size.heightPixels) px), its place \(terminal.frame) holds \(expected);"
                + " keyboard up \(keyboard.isVisible), covers \(keyboard.overlap), undocked \(keyboard.isUndocked);"
                + " columns \(size.columns), sent to the shell \(tab.store.viewportColumns ?? 0)",
        )
        terminal.fitToSize()
    }
}
