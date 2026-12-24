//
//  WindowDragView.swift
//  iGhostVT
//

import AppKit

/// Bare chrome: dragging it moves the window, and a double-click does what the system does for a title bar.
class WindowDragView: NSView {
    private var press: NSEvent?

    override var isFlipped: Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        press = event
    }

    override func mouseDragged(with _: NSEvent) {
        guard let press else { return }
        self.press = nil
        window?.moveWithPointer(from: press)
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        press = nil
        if event.clickCount == 2 {
            window?.performTitlebarDoubleClick()
        }
    }
}

extension NSWindow {
    /// The window is not movable on its own, or a press in the title bar's band would never reach the tabs there. It has
    /// to be for as long as this drag lasts, and AppKit may never report the button going up.
    func moveWithPointer(from press: NSEvent) {
        let staysPut = !isMovable
        isMovable = true
        performDrag(with: press)
        guard staysPut else { return }
        Task { @MainActor [weak self] in
            while NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            self?.isMovable = false
        }
    }

    func performTitlebarDoubleClick() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "None":
            return
        case "Minimize":
            performMiniaturize(nil)
        default:
            performZoom(nil)
        }
    }
}
