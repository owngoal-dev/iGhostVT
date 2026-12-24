//
//  NewTabPopover.swift
//  iGhostVT
//

import AppKit

/// Every + on the Mac comes here: a new tab at once when there is nothing to choose between, or else the popover.
@MainActor
enum NewTabPopover {
    private static let host = PopoverHost()

    static func open(
        from anchor: NSView,
        edge: NSRectEdge,
        tabManager: TabManager,
        scope: NewTabMenuScope,
        onOpen: @escaping () -> Void,
    ) {
        if let origin = NewTabDirectoryChoices(tabManager: tabManager).plainOrigin(for: scope) {
            tabManager.newTab(origin)
            onOpen()
            return
        }
        // The press on the button already closed its popover; it should not come back with the release.
        guard !host.hasJustClosed(from: anchor) else { return }
        NewTabDirectoryChoices.askRemoteDevices()
        host.show(from: anchor, edge: edge) { dismiss in
            NewTabPickerController(
                tabManager: tabManager,
                scope: pickerScope(scope),
                dismiss: dismiss,
                onOpen: onOpen,
            )
        }
    }

    private static func pickerScope(_ scope: NewTabMenuScope) -> NewTabPickerContent.Scope {
        switch scope {
        case .allDevices: .all
        case .device(hostID: nil): .local
        case let .device(hostID?): .host(hostID)
        }
    }
}

@MainActor
private final class PopoverHost: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?
    private weak var anchor: NSView?
    private var closedAt = -TimeInterval.infinity

    func hasJustClosed(from view: NSView) -> Bool {
        view === anchor && ProcessInfo.processInfo.systemUptime - closedAt < 0.3
    }

    func show(from anchor: NSView, edge: NSRectEdge, content: (_ dismiss: @escaping () -> Void) -> NSViewController) {
        popover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = content { [weak popover] in popover?.close() }
        self.popover = popover
        self.anchor = anchor
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
    }

    func popoverWillClose(_ notification: Notification) {
        guard notification.object as? NSPopover === popover else { return }
        closedAt = ProcessInfo.processInfo.systemUptime
        popover = nil
    }
}
