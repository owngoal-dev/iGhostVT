//
//  TabContextMenu.swift
//  iGhostVT
//

import GhosttyTerminal
import SwiftUI
import UIKit

/// Shared tab context menu. Observes `TabAttributes` (never `TerminalTab`) so retitles don't rebuild an open UIKit menu.
/// Runs from the terminal's contents to the tab itself to Close, shorter titles first, in the menu bar's relative order.
struct TabContextMenu: View {
    let tab: TerminalTab
    let tabManager: TabManager
    let window: UIWindow?
    @ObservedObject private var attributes: TabAttributes
    @AppStorage(TerminalFontSize.key) private var baseFontSize = TerminalFontSize.default

    init(tab: TerminalTab, tabManager: TabManager, window: UIWindow?) {
        self.tab = tab
        self.tabManager = tabManager
        self.window = window
        attributes = tab.attributes
    }

    var body: some View {
        #if DEBUG
            let _ = BodyTrace.note("TabContextMenu")
        #endif
        Menu {
            Button(action: copyText) {
                Label("Copy Text", systemImage: "doc.plaintext")
            }
            Button(action: copyImage) {
                Label("Copy as Image", systemImage: "photo.on.rectangle")
            }
            Button(action: { TabPageExport.exportText(of: tab, in: window) }) {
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
        Button(action: clearScreen) {
            Label("Clear Screen", systemImage: "clear")
        }
        // Comes and goes with the files, so it sits last and moves no other row of the group.
        droppedFiles
        Divider()
        lockMenu
        Button(action: duplicate) {
            Label("Duplicate Tab", systemImage: "plus.square.on.square")
        }
        if TabWindowMove.isAvailable {
            TabMoveButton(tab: tab, tabManager: tabManager)
        }
        Divider()
        Button(role: .destructive, action: { tabManager.requestClose(tab, from: .contextMenu) }) {
            Label("Close Tab", systemImage: "trash")
        }
        // iOS 26 draws a menu's icons in the accent color, a destructive one's too.
        .tint(.red)
    }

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
        }
    }

    private var textSizeMenu: some View {
        Menu {
            Section {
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
            } header: {
                Text(verbatim: fontSizeDescription)
            }
        } label: {
            Label("Text Size", systemImage: "textformat.size")
        }
    }

    // Derived from observed storage + offset so the menu updates without reading the surface directly.
    private var fontSizeDescription: String {
        TerminalFontSize.formatted(
            min(
                max(baseFontSize + attributes.fontOffset, TerminalFontSize.range.lowerBound),
                TerminalFontSize.range.upperBound
            ),
        )
    }

    private func find() {
        // Closing the overview gives the terminal its keyboard back, but only after Find has opened.
        let interface = (window as? TerminalWindow)?.interface
        let terminalHadFocus = interface.map { $0.isSwitcherShowing && $0.keyboardVisibleBeforeSwitcher } ?? false
        bringForward { tab.search.present(terminalHadFocus: terminalHadFocus) }
    }

    private func clearScreen() {
        tab.clearScreen()
    }

    private func duplicate() {
        tabManager.duplicate(tab)
        (window as? TerminalWindow)?.interface.closeSwitcher()
    }

    private func pasteDroppedFile(_ file: DroppedFile) {
        bringForward {
            Task { await tab.pasteDroppedFile(file) }
        }
    }

    private func bringForward(then action: @escaping () -> Void) {
        tabManager.activate(tab)
        if let window = window as? TerminalWindow {
            window.interface.closeSwitcher(then: action)
        } else {
            action()
        }
    }

    @ViewBuilder
    private var lockMenu: some View {
        #if targetEnvironment(macCatalyst)
            lockControls
        #else
            Menu {
                lockControls
            } label: {
                Label("Lock", systemImage: attributes.lock == nil ? "lock" : "lock.fill")
            }
        #endif
    }

    @ViewBuilder
    private var lockControls: some View {
        lockControl(
            $attributes.isLocked,
            lock: "Lock Tab",
            lockImage: "lock.rectangle",
            unlock: "Unlock Tab",
            unlockImage: "lock.open"
        )
        // Software keyboard lock is iOS-only (Catalyst has no software keyboard to lock).
        #if !targetEnvironment(macCatalyst)
            lockControl(
                $attributes.isKeyboardLocked,
                lock: "Lock Keyboard",
                lockImage: "keyboard",
                unlock: "Unlock Keyboard",
                unlockImage: "keyboard",
            )
        #endif
    }

    // Use Toggle checkmarks on iOS 16+; state-named buttons on iOS 15 where menu toggles don't render checkmarks.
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

    private func copyText() {
        UIPasteboard.general.string = TabPageExport.pageText(of: tab)
        CopiedIndicator.present(in: window)
    }

    // MARK: - The page as an image

    private func copyImage() {
        guard let image = surfaceImage() ?? renderedTextImage() else { return }
        UIPasteboard.general.image = image
        CopiedIndicator.present(in: window)
    }

    // Only snapshot while the surface is actively rendering; paused background tabs fall back to rendered text.
    private func surfaceImage() -> UIImage? {
        guard tab.terminal.isSurfaceVisible else { return nil }
        return tab.terminalView?.picture()
    }

    private func renderedTextImage() -> UIImage? {
        let text = TabPageExport.pageText(of: tab)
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
}

/// Observes `TabManager` separately so tab-list changes don't force `TabContextMenu` to observe `TabManager`.
private struct TabMoveButton: View {
    let tab: TerminalTab
    @ObservedObject var tabManager: TabManager
    @ObservedObject private var attributes: TabAttributes

    init(tab: TerminalTab, tabManager: TabManager) {
        self.tab = tab
        self.tabManager = tabManager
        attributes = tab.attributes
    }

    var body: some View {
        if attributes.sessionID != nil, TabWindowMove.canMove(tab, in: tabManager) {
            Button(action: { TabWindowMove.moveToNewWindow(tab, from: tabManager) }) {
                Label("Move to New Window", systemImage: "macwindow.on.rectangle")
            }
        }
    }
}

/// The ⋯ menu: what opens something new, then the active tab's own menu.
struct TabOverflowMenuContent: View {
    @ObservedObject var tabManager: TabManager
    let window: UIWindow?
    /// Passed only by a bar that shows no + beside this menu.
    var newTabRows: NewTabMenuRows?

    private var opensWindows: Bool {
        UIApplication.shared.supportsMultipleScenes
    }

    var body: some View {
        #if DEBUG
            let _ = BodyTrace.note("TabOverflowMenuContent")
        #endif
        #if !targetEnvironment(macCatalyst)
            if let newTabRows {
                NewTabSubmenu(tabManager: tabManager, rows: newTabRows)
            }
        #endif
        if opensWindows {
            Button(action: { AppWindows.openWindow() }) {
                Label("New Window", systemImage: "macwindow.badge.plus")
            }
        }
        if let tab = tabManager.activeTab {
            if newTabRows != nil || opensWindows {
                Divider()
            }
            TabContextMenu(tab: tab, tabManager: tabManager, window: window)
        }
    }
}
