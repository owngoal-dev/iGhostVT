//
//  StatusCard.swift
//  iGhostVT
//

import AppKit
import Combine

/// The glass card over a terminal that cannot be used (`SessionStatusView`).
/// While it is up it is the first responder: nothing typed reaches the terminal, and Return presses the default button.
final class StatusCard: GlassPanelView {
    private static let width: CGFloat = 270

    /// Cards of tabs behind stay in place; only the one in front may take the keyboard.
    var claimsFirstResponder: Bool {
        didSet {
            guard claimsFirstResponder != oldValue else { return }
            if claimsFirstResponder {
                claimFirstResponder()
            } else if window?.firstResponder === self {
                window?.makeFirstResponder(nil)
            }
        }
    }

    private let defaultAction: AlertAction?
    private var focusChanges: AnyCancellable?

    init(_ content: TerminalStatusContent.Card, claimsFirstResponder: Bool) {
        defaultAction = content.actions.defaultAction
        self.claimsFirstResponder = claimsFirstResponder

        let icon = NSImageView()
        icon.image = NSImage(named: "AlertIcon")
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        icon.layer?.cornerRadius = DS.Radius.m
        icon.layer?.cornerCurve = .continuous
        icon.layer?.masksToBounds = true
        icon.setAccessibilityElement(false)

        let titleLabel = WrappingLabel(.title)
        titleLabel.stringValue = content.title
        titleLabel.alignment = .center
        let messageLabel = WrappingLabel(.detail, lines: 6)
        messageLabel.stringValue = content.message
        messageLabel.isHidden = content.message.isEmpty
        messageLabel.alignment = .center

        let actions = content.actions
        let buttons = NSStackView(views: actions.map { [defaultAction] action in
            StatusCardButton(action, isFilled: action.id == defaultAction?.id)
        })
        buttons.orientation = actions.count > 2 ? .vertical : .horizontal
        buttons.alignment = actions.count > 2 ? .leading : .top
        buttons.distribution = actions.count > 2 ? .fill : .fillEqually
        buttons.spacing = DS.Padding.s

        let rows = NSStackView(views: [icon, titleLabel, messageLabel, buttons])
        rows.orientation = .vertical
        rows.alignment = .centerX
        rows.spacing = DS.Padding.l
        super.init(
            rows,
            shape: .rounded(DS.Radius.l),
            padding: NSSize(width: DS.Padding.l, height: DS.Padding.l),
        )

        let fullWidth = widthAnchor.constraint(equalToConstant: Self.width)
        // Above what the texts ask for, below the window's own width, which must not give way to a card.
        fullWidth.priority = .init(NSLayoutConstraint.Priority.dragThatCannotResizeWindow.rawValue - 10)
        NSLayoutConstraint.activate([
            fullWidth,
            widthAnchor.constraint(lessThanOrEqualToConstant: Self.width),
            icon.widthAnchor.constraint(equalToConstant: 49),
            icon.heightAnchor.constraint(equalToConstant: 49),
            titleLabel.widthAnchor.constraint(equalTo: rows.widthAnchor),
            messageLabel.widthAnchor.constraint(equalTo: rows.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: rows.widthAnchor),
        ])
        // As wide as the card one above the other, as tall as the taller one side by side.
        for button in buttons.arrangedSubviews {
            (buttons.orientation == .vertical
                ? button.widthAnchor.constraint(equalTo: buttons.widthAnchor)
                : button.heightAnchor.constraint(equalTo: buttons.heightAnchor)).isActive = true
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityModal(true)
        setAccessibilityLabel(content.title)
    }

    // MARK: - Keyboard

    override var acceptsFirstResponder: Bool {
        claimsFirstResponder
    }

    /// At once, so nothing typed while the card fades in reaches the terminal, and again whenever the window's keyboard
    /// goes to nobody: the find field has closed.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusChanges = window?.publisher(for: \.firstResponder)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.claimFirstResponder() }
        claimFirstResponder()
    }

    /// Only from the terminal it covers, not from the overview.
    private func claimFirstResponder() {
        guard claimsFirstResponder, let window,
              window.firstResponder === window || window.firstResponder is LockableTerminalView
        else { return }
        window.makeFirstResponder(self)
    }

    /// Every other key ends here, without a beep. Shortcuts with ⌘ or ⌃ have been through the menu bar by now, others
    /// have not.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty,
           event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\u{3}"
        {
            if !event.isARepeat {
                defaultAction?.handler()
            }
        } else {
            MainMenu.perform(event)
        }
    }

    override func keyUp(with _: NSEvent) {}
}

private final class StatusCardButton: NSButton {
    private let caption: WrappingLabel
    private let isFilled: Bool
    private let handler: () -> Void
    private var accentChanges: AnyCancellable?

    init(_ action: AlertAction, isFilled: Bool) {
        self.isFilled = isFilled
        handler = action.handler
        caption = WrappingLabel(isFilled ? .controlEmphasis : .body, color: isFilled ? .white : .controlAccentColor)
        super.init(frame: .zero)
        title = ""
        isBordered = false
        refusesFirstResponder = true
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        target = self
        self.action = #selector(press)
        caption.stringValue = action.title
        caption.alignment = .center
        caption.translatesAutoresizingMaskIntoConstraints = false
        caption.setAccessibilityElement(false)
        addSubview(caption)
        let padding = DS.Padding.s
        NSLayoutConstraint.activate([
            caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            caption.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            caption.centerYAnchor.constraint(equalTo: centerYAnchor),
            caption.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: padding),
        ])
        let height = heightAnchor.constraint(equalTo: caption.heightAnchor, constant: 2 * padding)
        // Gives way to the caption of the button beside it.
        height.priority = .defaultHigh - 1
        height.isActive = true
        setAccessibilityLabel(action.title)
        accentChanges = NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)
            .sink { [weak self] _ in self?.needsDisplay = true }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The caption alone sizes the button, over as many lines as it takes.
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override var isHighlighted: Bool {
        didSet { alphaValue = isHighlighted ? 0.75 : 1 }
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        layer?.cornerRadius = DS.Radius.m
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.backgroundColor = isFilled ? NSColor.controlAccentColor.cgColor : nil
    }

    @objc private func press() {
        handler()
    }
}
