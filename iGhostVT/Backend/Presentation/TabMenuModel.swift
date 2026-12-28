//
//  TabMenuModel.swift
//  iGhostVT
//

import Foundation
import GhosttyTerminal
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

struct TabMenuItem {
    enum Content {
        case action(@MainActor () -> Void)
        case submenu(title: String?, items: [TabMenuItem])
    }

    let title: String
    /// Empty for a row without an icon.
    let symbol: String
    var isOn = false
    var isEnabled = true
    var isDestructive = false
    let content: Content
}

/// A tab's menu. Runs from the terminal's contents to the tab itself to Close, shorter titles first, in the menu bar's
/// relative order. Read once as the menu opens, so nothing that changes behind it can rebuild or close it.
@MainActor
enum TabMenuModel {
    static func sections(
        for tab: TerminalTab,
        in tabManager: TabManager,
        interface: WindowInterfaceState,
    ) -> [[TabMenuItem]] {
        var contents = [
            copyMenu(for: tab, interface: interface),
            find(in: tab, tabManager: tabManager, interface: interface),
            textSizeMenu(for: tab),
            TabMenuItem(
                title: String(localized: "Clear Screen"),
                symbol: "clear",
                content: .action { tab.clearScreen() },
            ),
        ]
        #if os(iOS) && !targetEnvironment(macCatalyst)
            contents.insert(contentsOf: [
                attachMenu(for: tab, in: tabManager, interface: interface),
                TabMenuItem(
                    title: String(localized: "Compose…"),
                    symbol: "square.and.pencil",
                    isEnabled: tab.composer.isAvailable?() ?? true,
                    content: .action {
                        bringForward(tab, in: tabManager, interface: interface) { tab.composer.present() }
                    },
                ),
            ], at: 2)
        #endif
        // Comes and goes with the files, so it sits last and moves no other row of the group.
        let files = tab.attributes.droppedFiles.filter(\.isAvailable)
        if !files.isEmpty {
            contents.append(TabMenuItem(
                title: String(localized: "Dropped Files"),
                symbol: "tray.and.arrow.down",
                content: .submenu(title: nil, items: files.map { file in
                    TabMenuItem(title: file.name, symbol: "", content: .action {
                        bringForward(tab, in: tabManager, interface: interface) {
                            Task { await tab.pasteDroppedFile(file) }
                        }
                    })
                }),
            ))
        }
        var placement = [
            lockItem(for: tab),
            TabMenuItem(
                title: String(localized: "Duplicate Tab"),
                symbol: "plus.square.on.square",
                content: .action {
                    tabManager.duplicate(tab)
                    interface.closeSwitcher()
                },
            ),
        ]
        if TabWindowMove.canMove(tab, in: tabManager) {
            placement.append(TabMenuItem(
                title: String(localized: "Move to New Window"),
                symbol: "macwindow.on.rectangle",
                content: .action { TabWindowMove.moveToNewWindow(tab, from: tabManager) },
            ))
        }
        let close = TabMenuItem(
            title: String(localized: "Close Tab"),
            symbol: "trash",
            isDestructive: true,
            content: .action { tabManager.requestClose(tab, from: .contextMenu) },
        )
        return [contents, placement, [close]]
    }

    /// Absent without tabs: a ⋯ menu would hold nothing else then, so the bars show none.
    static func newWindowItem(in tabManager: TabManager) -> TabMenuItem? {
        guard AppWindows.supportsMultipleWindows, !tabManager.tabs.isEmpty else { return nil }
        return TabMenuItem(
            title: String(localized: "New Window"),
            symbol: "macwindow.badge.plus",
            content: .action { AppWindows.openWindow() },
        )
    }

    // MARK: - Copy

    private static func copyMenu(for tab: TerminalTab, interface: WindowInterfaceState) -> TabMenuItem {
        TabMenuItem(
            title: String(localized: "Copy"),
            symbol: "doc.on.doc",
            content: .submenu(title: nil, items: [
                TabMenuItem(title: String(localized: "Copy Text"), symbol: "doc.plaintext", content: .action {
                    copyToPasteboard(TabPageExport.pageText(of: tab))
                    CopiedIndicator.present(in: interface.window)
                }),
                TabMenuItem(title: String(localized: "Copy as Image"), symbol: "photo.on.rectangle", content: .action {
                    guard let image = surfaceImage(of: tab) ?? textImage(of: tab) else { return }
                    copyImage(image)
                    CopiedIndicator.present(in: interface.window)
                }),
                TabMenuItem(title: String(localized: "Export Text…"), symbol: "square.and.arrow.up", content: .action {
                    TabPageExport.exportText(of: tab, in: interface.window)
                }),
            ]),
        )
    }

    private static func copyImage(_ image: PlatformImage) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
        #else
            UIPasteboard.general.image = image
        #endif
    }

    /// Only a surface that is drawing has a picture; a tab behind is drawn from its text.
    private static func surfaceImage(of tab: TerminalTab) -> PlatformImage? {
        guard tab.terminal.isSurfaceVisible else { return nil }
        return tab.terminalView?.picture()
    }

    private static func textImage(of tab: TerminalTab) -> PlatformImage? {
        let text = TabPageExport.pageText(of: tab)
        guard !text.isEmpty else { return nil }
        #if os(macOS)
            let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            let ink = NSColor.labelColor
            let paper = NSColor.textBackgroundColor
        #else
            let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            let ink = UIColor.label
            let paper = UIColor.systemBackground
        #endif
        let page = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
        let padding: CGFloat = 16
        let bounds = page.boundingRect(
            with: CGSize(width: 4096, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            context: nil,
        )
        let size = CGSize(
            width: ceil(bounds.width) + padding * 2,
            height: ceil(bounds.height) + padding * 2,
        )
        let draw = {
            paper.setFill()
            #if os(macOS)
                CGRect(origin: .zero, size: size).fill()
            #else
                UIRectFill(CGRect(origin: .zero, size: size))
            #endif
            page.draw(at: CGPoint(x: padding, y: padding))
        }
        #if os(macOS)
            let image = NSImage(size: size)
            image.lockFocusFlipped(true)
            draw()
            image.unlockFocus()
            return image
        #else
            return UIGraphicsImageRenderer(size: size).image { _ in draw() }
        #endif
    }

    // MARK: - Find and dropped files

    private static func find(
        in tab: TerminalTab,
        tabManager: TabManager,
        interface: WindowInterfaceState,
    ) -> TabMenuItem {
        TabMenuItem(
            title: String(localized: "Find…"),
            symbol: "magnifyingglass",
            isEnabled: !tab.isCoveredByStatusAlert,
            content: .action {
                // Closing the overview gives the terminal its keyboard back, but only after Find has opened.
                let terminalHadFocus = interface.isSwitcherShowing && interface.keyboardVisibleBeforeSwitcher
                bringForward(tab, in: tabManager, interface: interface) {
                    tab.search.present(terminalHadFocus: terminalHadFocus)
                }
            },
        )
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
        /// Also here for iOS 15, where a terminal has no touch menu.
        private static func attachMenu(
            for tab: TerminalTab,
            in tabManager: TabManager,
            interface: WindowInterfaceState,
        ) -> TabMenuItem {
            let isEnabled = !tab.isLocked && !tab.isCoveredByStatusAlert
            return TabMenuItem(
                title: AttachmentPicker.menuTitle,
                symbol: AttachmentPicker.menuSymbol,
                content: .submenu(title: nil, items: AttachmentPicker.Source.allCases.map { source in
                    TabMenuItem(title: source.title, symbol: source.symbol, isEnabled: isEnabled, content: .action {
                        bringForward(tab, in: tabManager, interface: interface) {
                            guard let terminal = tab.terminalView else { return }
                            AttachmentPicker.present(source, for: terminal)
                        }
                    })
                }),
            )
        }
    #endif

    /// `action` waits for the overview to go: a field behind it cannot keep the keyboard.
    private static func bringForward(
        _ tab: TerminalTab,
        in tabManager: TabManager,
        interface: WindowInterfaceState,
        then action: @escaping () -> Void,
    ) {
        tabManager.activate(tab)
        interface.closeSwitcher(then: action)
    }

    // MARK: - Text size

    private static func textSizeMenu(for tab: TerminalTab) -> TabMenuItem {
        let offset = tab.attributes.fontOffset
        return TabMenuItem(
            title: String(localized: "Text Size"),
            symbol: "textformat.size",
            content: .submenu(
                title: TerminalFontSize.formatted(Int(TerminalFontSize.size(offset: offset))),
                items: [
                    TabMenuItem(
                        title: String(localized: "Bigger"),
                        symbol: "plus.magnifyingglass",
                        isEnabled: tab.fontSize.canStep(by: 1),
                        content: .action { tab.fontSize.step(by: 1) },
                    ),
                    TabMenuItem(
                        title: String(localized: "Smaller"),
                        symbol: "minus.magnifyingglass",
                        isEnabled: tab.fontSize.canStep(by: -1),
                        content: .action { tab.fontSize.step(by: -1) },
                    ),
                    TabMenuItem(
                        title: String(localized: "Actual Size"),
                        symbol: "1.magnifyingglass",
                        isEnabled: offset != 0,
                        content: .action { tab.fontSize.reset() },
                    ),
                ],
            ),
        )
    }

    // MARK: - Lock

    /// A Mac has no software keyboard to lock, which leaves one row and no submenu.
    private static func lockItem(for tab: TerminalTab) -> TabMenuItem {
        let attributes = tab.attributes
        let interaction = lockToggle(
            isOn: attributes.isLocked,
            lock: "Lock Tab",
            symbol: "lock.rectangle",
            unlock: "Unlock Tab",
            unlockSymbol: "lock.open",
        ) { attributes.isLocked = $0 }
        #if os(macOS)
            return interaction
        #else
            let keyboard = lockToggle(
                isOn: attributes.isKeyboardLocked,
                lock: "Lock Keyboard",
                symbol: "keyboard",
                unlock: "Unlock Keyboard",
                unlockSymbol: "keyboard",
            ) { attributes.isKeyboardLocked = $0 }
            return TabMenuItem(
                title: String(localized: "Lock"),
                symbol: attributes.lock == nil ? "lock" : "lock.fill",
                content: .submenu(title: nil, items: [interaction, keyboard]),
            )
        #endif
    }

    /// Checked while on; iOS 15 names what the row will do instead, as its menus have always read there.
    private static func lockToggle(
        isOn: Bool,
        lock: String.LocalizationValue,
        symbol: String,
        unlock: String.LocalizationValue,
        unlockSymbol: String,
        set: @escaping @MainActor (Bool) -> Void,
    ) -> TabMenuItem {
        if #available(iOS 16.0, *) {
            return TabMenuItem(
                title: String(localized: lock),
                symbol: symbol,
                isOn: isOn,
                content: .action { set(!isOn) },
            )
        }
        return TabMenuItem(
            title: String(localized: isOn ? unlock : lock),
            symbol: isOn ? unlockSymbol : symbol,
            content: .action { set(!isOn) },
        )
    }
}
