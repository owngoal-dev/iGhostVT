//
//  TabContextMenu.swift
//  iGhostVT
//

import GhosttyTerminal
import SwiftUI
import UIKit

/// The context menu shared by every presentation of a tab — the strip's
/// chips, the title capsule, the sidebar rows, and the switcher cards.
///
/// Copy and export read the viewport ("the page", see `TabPageExport`):
/// what the terminal is showing right now, trailing padding stripped. Copy
/// as Image prefers the surface's real pixels and falls back to drawing the
/// text for a tab whose surface is not currently rendering.
///
/// It observes the tab's `TabAttributes` and nothing else. The tab itself
/// republishes on every retitle, and UIKit rebuilds a menu that is open
/// whenever SwiftUI re-evaluates its content — so a menu that watched the
/// tab flickered grey and lost taps for as long as the terminal printed.
/// Everything else it shows is fixed, and copy and export read the page
/// when they are tapped. The views that host it follow the same rule: the
/// one carrying `.contextMenu` observes nothing that output changes, and
/// its title and badge are child views that observe for themselves.
struct TabContextMenu: View {
    let tab: TerminalTab
    let tabManager: TabManager
    let window: UIWindow?
    @ObservedObject private var attributes: TabAttributes
    @ObservedObject private var lockAttributes: TabAttributes
    /// Settings ▸ Text Size, so the size Text Size names follows it; it
    /// changes only in Settings, never with output.
    @AppStorage(TerminalFontSize.key) private var baseFontSize = TerminalFontSize.default

    init(tab: TerminalTab, tabManager: TabManager, window: UIWindow?) {
        self.tab = tab
        self.tabManager = tabManager
        self.window = window
        attributes = tab.attributes
        lockAttributes = tab.lockAttributes
    }

    var body: some View {
        terminalActions
        #if canImport(TmuxControl)
            if tab.store.tmux.isPresented {
                Divider()
                TmuxTabActions(tab: tab, window: window)
            }
        #endif
        Divider()
        Button(role: .destructive, action: { tabManager.requestClose(tab, from: .contextMenu) }) {
            Label("Close Tab", systemImage: "trash")
        }
    }

    @ViewBuilder private var terminalActions: some View {
        #if DEBUG
            let _ = BodyTrace.note("TabContextMenu")
        #endif
        droppedFiles
        // Copy, Find…, then the tab's lock: copying and the locks are
        // submenus, so the menu stays short.
        Menu {
            Button(action: copyText) {
                Label("Copy Text", systemImage: "doc.on.doc")
            }
            Button(action: copyImage) {
                Label("Copy as Image", systemImage: "photo.on.rectangle")
            }
            Button(action: exportText) {
                Label("Export Text…", systemImage: "square.and.arrow.up")
            }
        } label: {
            Label("Copy", systemImage: "doc.on.doc")
        }
        Button(action: find) {
            Label("Find…", systemImage: "magnifyingglass")
        }
        .disabled(tab.isCoveredByStatusAlert)
        textSizeMenu
        // What happens to the tab — its lock, its window — then Close Tab
        // in a section of its own, last.
        Divider()
        lockMenu
        if TabWindowMove.isAvailable, tab.tmuxWindowID == nil {
            TabMoveButton(tab: tab, tabManager: tabManager)
        }
    }

    /// The files dropped on this tab (`TabAttributes.droppedFiles`), each
    /// pasted again as its path. Names only — a row of file icons read as
    /// clutter. Absent until something was dropped; a local copy the
    /// staging sweep has since removed is left out.
    @ViewBuilder
    private var droppedFiles: some View {
        let files = attributes.droppedFiles.filter(\.isAvailable)
        if !files.isEmpty {
            Menu {
                ForEach(files) { file in
                    Button(file.name) { pasteDroppedFile(file) }
                }
            } label: {
                Label("Dropped Files", systemImage: "tray.and.arrow.down")
            }
            Divider()
        }
    }

    /// The tab's own size, a point at a time, and back to Settings ▸ Text
    /// Size: its offset (`TabFontSize`), never the setting. The size the
    /// tab is at heads the list.
    private var textSizeMenu: some View {
        Menu {
            Text(verbatim: fontSizeDescription)
            Button(action: { tab.fontSize.step(by: 1) }) {
                Label("Bigger", systemImage: "plus.magnifyingglass")
            }
            .disabled(!tab.fontSize.canStep(by: 1))
            Button(action: { tab.fontSize.step(by: -1) }) {
                Label("Smaller", systemImage: "minus.magnifyingglass")
            }
            .disabled(!tab.fontSize.canStep(by: -1))
            Button(action: { tab.fontSize.reset() }) {
                Label("Actual Size", systemImage: "1.magnifyingglass")
            }
            .disabled(attributes.fontOffset == 0)
        } label: {
            Label("Text Size", systemImage: "textformat.size")
        }
    }

    /// Read off the setting and the offset, which are what this view
    /// observes; the surface's own size would not redraw the menu.
    private var fontSizeDescription: String {
        String.localizedStringWithFormat(
            NSLocalizedString("%lld pt", comment: "A font size in points"),
            min(max(baseFontSize + attributes.fontOffset, TerminalFontSize.range.lowerBound), TerminalFontSize.range.upperBound),
        )
    }

    private func find() {
        tabManager.activate(tab)
        tab.presentFind()
    }

    private func pasteDroppedFile(_ file: DroppedFile) {
        tabManager.activate(tab)
        Task { await tab.pasteDroppedFile(file) }
    }

    /// The locks as a submenu, its glyph filled while one is on. The Mac
    /// has only Lock Tab, which a submenu of one would hide for nothing.
    @ViewBuilder
    private var lockMenu: some View {
        #if targetEnvironment(macCatalyst)
            lockControls
        #else
            Menu {
                lockControls
            } label: {
                Label("Lock", systemImage: lockAttributes.lock == nil ? "lock" : "lock.fill")
            }
        #endif
    }

    /// Checkmarked toggles where the menu system renders them (iOS 16);
    /// state-named buttons before that, because a pre-16 menu shows no
    /// checkmark and a static "Lock Tab" would read as unlocked forever.
    /// The two are one choice: `TabAttributes.lock` holds at most one of
    /// them, so turning on the other lock switches, and turning off the one
    /// that is on clears it.
    @ViewBuilder
    private var lockControls: some View {
        lockControl($lockAttributes.isLocked, lock: "Lock Tab", lockImage: "lock", unlock: "Unlock Tab", unlockImage: "lock.open")
        // Not on the Mac: there is no software keyboard to lock, and the
        // empty-inputView trick deliberately lets hardware keys through —
        // which is every key a Mac has, so the lock read as broken there.
        #if !targetEnvironment(macCatalyst)
            lockControl(
                $lockAttributes.isKeyboardLocked,
                lock: "Lock Keyboard",
                lockImage: "keyboard",
                unlock: "Unlock Keyboard",
                unlockImage: "keyboard",
            )
        #endif
    }

    @ViewBuilder
    private func lockControl(
        _ isLocked: Binding<Bool>,
        lock: LocalizedStringKey,
        lockImage: String,
        unlock: LocalizedStringKey,
        unlockImage: String,
    ) -> some View {
        if #available(iOS 16.0, *) {
            Toggle(isOn: isLocked) {
                Label(lock, systemImage: lockImage)
            }
        } else if isLocked.wrappedValue {
            Button(action: { isLocked.wrappedValue = false }) {
                Label(unlock, systemImage: unlockImage)
            }
        } else {
            Button(action: { isLocked.wrappedValue = true }) {
                Label(lock, systemImage: lockImage)
            }
        }
    }

    // MARK: - The page as text

    private var pageText: String {
        TabPageExport.pageText(of: tab)
    }

    private func copyText() {
        UIPasteboard.general.string = pageText
        CopiedIndicator.present(in: window)
    }

    // MARK: - The page as an image

    private func copyImage() {
        guard let image = surfaceImage() ?? renderedTextImage() else { return }
        UIPasteboard.general.image = image
        CopiedIndicator.present(in: window)
    }

    /// The surface's real pixels — only while it is rendering. A background
    /// tab's surface is paused (`isSurfaceVisible == false`) and its last
    /// frame cannot be trusted to exist; the text fallback covers it.
    private func surfaceImage() -> UIImage? {
        guard let terminal = tab.actionTerminal, terminal.isSurfaceVisible else { return nil }
        return terminal.attachedPlatformView?.snapshotImage()
    }

    /// The page text drawn in a monospaced face on the system background —
    /// deterministic, works for any tab in any presentation context.
    private func renderedTextImage() -> UIImage? {
        let text = pageText
        guard !text.isEmpty else { return nil }
        let textAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: UIColor.label,
        ]
        let padding: CGFloat = 16
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: 4096, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: textAttributes,
            context: nil,
        )
        let size = CGSize(
            width: ceil(bounds.width) + padding * 2,
            height: ceil(bounds.height) + padding * 2,
        )
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            UIColor.systemBackground.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            (text as NSString).draw(
                at: CGPoint(x: padding, y: padding),
                withAttributes: textAttributes,
            )
        }
    }

    // MARK: - Export

    private func exportText() {
        TabPageExport.exportText(of: tab, in: window)
    }
}

/// Move to New Window (`TabWindowMove`). Its own view because it is the
/// one item that changes while the menu could be open: it appears once the
/// tab has a session and the window a second tab, and it observes those
/// two things alone — the session id on `TabAttributes`, and the tab list,
/// which changes when a tab comes or goes, never with output.
private struct TabMoveButton: View {
    let tab: TerminalTab
    @ObservedObject var tabManager: TabManager
    @ObservedObject private var attributes: TabAttributes

    init(tab: TerminalTab, tabManager: TabManager) {
        self.tab = tab
        self.tabManager = tabManager
        attributes = tab.attributes
    }

    /// Left out, not greyed, when it cannot act: a disabled row for the
    /// window's only tab is an item the user can never use from here.
    var body: some View {
        if attributes.sessionID != nil, tabManager.tabs.count >= 2 {
            Button(action: { TabWindowMove.moveToNewWindow(tab, from: tabManager) }) {
                Label("Move to New Window", systemImage: "macwindow.on.rectangle")
            }
        }
    }
}

/// New Tab / New Window (where there can be another window), then the
/// active tab's own menu. The iPad strip and the compact bar both open
/// this from their trailing ⋯.
///
/// New Tab is the same control the `+` is, so it opens as a submenu of
/// directories once there are any. On a phone with tabs open this is the
/// only new-tab control on screen — the bar shows the title capsule
/// instead — so the choice has to be reachable from here.
struct TabOverflowMenuContent: View {
    @ObservedObject var tabManager: TabManager
    let window: UIWindow?
    /// The New Tab rows this menu's host took (`NewTabSubmenu`).
    let newTabRows: NewTabMenuRows

    var body: some View {
        #if DEBUG
            let _ = BodyTrace.note("TabOverflowMenuContent")
        #endif
        if tabManager.hasActiveTmux {
            Button { tabManager.newTmuxTabIfActive() } label: {
                Label("New Tab", systemImage: "plus")
            }
        } else {
            NewTabSubmenu(tabManager: tabManager, rows: newTabRows) {
                Label("New Tab", systemImage: "plus")
            }
        }
        if UIApplication.shared.supportsMultipleScenes {
            Button {
                if !tabManager.newTmuxTabIfActive() { TerminalWindow.requestNewWindow() }
            } label: {
                Label("New Window", systemImage: "macwindow.badge.plus")
            }
        }
        if let tab = tabManager.activeTab {
            Divider()
            TabContextMenu(tab: tab, tabManager: tabManager, window: window)
        }
    }
}
