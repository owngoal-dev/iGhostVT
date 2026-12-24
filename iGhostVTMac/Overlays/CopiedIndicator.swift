//
//  CopiedIndicator.swift
//  iGhostVT
//

import AppKit

/// A capsule that drops in at the top of the window something was copied in, and goes by itself.
@MainActor
enum CopiedIndicator {
    private static let duration: TimeInterval = 1.5
    private weak static var shown: CopiedView?

    static func present(in window: PlatformWindow?) {
        guard let content = (window ?? AppWindows.keyWindow)?.frontSheet.contentView else { return }
        shown?.removeFromSuperview()
        let indicator = CopiedView()
        shown = indicator
        indicator.setFrameSize(indicator.fittingSize)
        let x = ((content.bounds.width - indicator.frame.width) / 2).rounded()
        let isFlipped = content.isFlipped
        let place = { (distance: CGFloat) in
            NSPoint(x: x, y: isFlipped ? distance : content.bounds.height - distance - indicator.frame.height)
        }
        indicator.autoresizingMask = [.minXMargin, .maxXMargin, isFlipped ? .maxYMargin : .minYMargin]
        indicator.setFrameOrigin(place(-indicator.frame.height))
        indicator.alphaValue = 0
        content.addSubview(indicator)
        indicator.layoutSubtreeIfNeeded()
        // Below the title bar where the content reaches under it.
        let inset = content.safeAreaInsets.top + DS.Padding.m
        DS.animate(.smooth) {
            indicator.alphaValue = 1
            indicator.setFrameOrigin(place(inset))
        }
        NSAccessibility.post(element: content.window ?? content, notification: .announcementRequested, userInfo: [
            .announcement: String(localized: "Copied"),
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak indicator] in
            guard let indicator else { return }
            DS.animate(.smooth) {
                indicator.alphaValue = 0
                indicator.setFrameOrigin(place(-indicator.frame.height))
            } completion: {
                indicator.removeFromSuperview()
            }
        }
    }
}

private final class CopiedView: GlassPanelView {
    init() {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        icon.symbolConfiguration = DS.symbolConfiguration(.labelEmphasis)
        icon.contentTintColor = .secondaryLabelColor
        let label = StyledLabel(.labelEmphasis, color: .secondaryLabelColor)
        label.stringValue = String(localized: "Copied")
        let row = NSStackView(views: [icon, label])
        row.spacing = DS.Padding.s
        super.init(row, shape: .capsule, padding: NSSize(width: DS.Padding.l, height: DS.Padding.m))
        translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(label.stringValue)
        setAccessibilityChildren([])
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}
