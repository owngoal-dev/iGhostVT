//
//  SetupPopover.swift
//  iGhostVT
//

import AppKit

/// A page in a popover that a click elsewhere closes.
class PopoverPage: NSViewController, NSPopoverDelegate {
    /// Held here while it is open: nobody else holds either.
    private var popover: NSPopover?

    final var isOpen: Bool {
        popover != nil
    }

    /// `edge` in `view`'s own coordinates.
    final func show(at rect: NSRect, of view: NSView, edge: NSRectEdge) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = self
        self.popover = popover
        popover.show(relativeTo: rect, of: view, preferredEdge: edge)
        // For Return, and for the field on a page that has one.
        self.view.window?.makeKey()
    }

    final func move(to rect: NSRect) {
        guard let popover, popover.positioningRect != rect else { return }
        popover.positioningRect = rect
    }

    final func close() {
        popover?.close()
    }

    func popoverDidClose(_: Notification) {
        popover = nil
    }

    /// Escape.
    override func cancelOperation(_: Any?) {
        close()
    }
}

/// A step of pairing: a symbol, a title, a line under it, and what the step is about.
class SetupPopover: PopoverPage {
    private static let width: CGFloat = 246
    private let page = NSStackView()

    override final func loadView() {
        page.orientation = .vertical
        page.spacing = DS.Padding.m
        let margin = DS.Padding.xl
        page.edgeInsets = NSEdgeInsets(top: margin, left: margin, bottom: margin, right: margin)
        page.setHuggingPriority(.required, for: .vertical)
        page.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        // Not the page itself: an alert covers the popover, which can be taller than the page then.
        view = NSView()
        page.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: view.topAnchor),
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        ])
    }

    /// `content` as wide as the page.
    final func showPage(
        symbol: String,
        tint: NSColor = .controlAccentColor,
        title: String,
        message: String,
        content: [NSView] = [],
        button: SettingsButton? = nil,
    ) {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 25, weight: .regular)
        icon.contentTintColor = tint
        icon.setAccessibilityElement(false)
        let heading = WrappingLabel(.title)
        heading.stringValue = title
        let note = WrappingLabel(.detail, color: .secondaryLabelColor)
        note.stringValue = message
        let contentWidth = Self.width - 2 * DS.Padding.xl
        for label in [heading, note] {
            label.alignment = .center
            label.preferredMaxLayoutWidth = contentWidth
        }
        // Return presses it.
        button?.keyEquivalent = "\r"
        page.setViews([icon, heading, note] + content + [button].compactMap(\.self), in: .top)
        for view in [heading, note] + content {
            view.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        }
        fit()
    }

    final func showPaired(with deviceName: String, message: String) {
        showPage(
            symbol: "checkmark.circle.fill",
            tint: .systemGreen,
            title: String.localizedStringWithFormat(
                NSLocalizedString("Paired with “%@”", comment: "%@ is the device that just paired"),
                deviceName,
            ),
            message: message,
            button: .push("Done") { [weak self] in self?.close() },
        )
    }

    /// The popover as tall as its page.
    final func fit() {
        preferredContentSize = page.fittingSize
    }

    /// The box digits stand in.
    static func digitBox(around digits: NSView) -> NSView {
        let box = FilledView(.quaternaryLabelColor.withAlphaComponent(0.08), radius: DS.Radius.l)
        digits.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(digits)
        NSLayoutConstraint.activate([
            digits.topAnchor.constraint(equalTo: box.topAnchor, constant: DS.Padding.m),
            digits.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -DS.Padding.m),
            digits.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: DS.Padding.s),
            digits.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -DS.Padding.s),
        ])
        return box
    }
}
