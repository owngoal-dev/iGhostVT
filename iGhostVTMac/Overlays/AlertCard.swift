//
//  AlertCard.swift
//  iGhostVT
//

import AppKit
import Combine

/// The glass card of an alert (`AlertViewController`) and of a terminal that cannot be used (`SessionStatusView`).
/// While it is up it is the first responder: nothing typed reaches the terminal, Return presses the default button, and
/// Escape or ⌘. the one that cancels.
final class AlertCard: GlassPanelView {
    static let backdropColor = NSColor.black.withAlphaComponent(0.25)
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
    private let cancelAction: AlertAction?
    private let isOverEverything: Bool
    private var focusChanges: AnyCancellable?

    private let titleLabel = WrappingLabel(.title)
    private let messageLabel = WrappingLabel(.detail, lines: 6)
    private let spinner = NSProgressIndicator()
    private let progressBar = NSProgressIndicator()

    /// `isOverEverything`: the keyboard is taken from whatever has it. A card within a tab takes it only from the
    /// terminal it covers, not from the overview or an alert.
    init(
        actions: [AlertAction],
        cancelAction: AlertAction? = nil,
        isOverEverything: Bool,
        claimsFirstResponder: Bool = true,
    ) {
        assert(actions.filter { $0.kind == .highlighted }.count <= 1, "an alert highlights one action at most")
        defaultAction = actions.defaultAction
        self.cancelAction = cancelAction
        self.isOverEverything = isOverEverything
        self.claimsFirstResponder = claimsFirstResponder

        let icon = NSImageView()
        icon.image = NSImage(named: "AlertIcon")
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        icon.layer?.cornerRadius = DS.Radius.m
        icon.layer?.cornerCurve = .continuous
        icon.layer?.masksToBounds = true
        icon.setAccessibilityElement(false)

        titleLabel.alignment = .center
        messageLabel.alignment = .center
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = true
        progressBar.style = .bar
        progressBar.controlSize = .small
        progressBar.isIndeterminate = false
        progressBar.maxValue = 1

        let rows = NSStackView(views: [icon, titleLabel, messageLabel, spinner, progressBar])
        rows.orientation = .vertical
        rows.alignment = .centerX
        rows.spacing = DS.Padding.l
        var buttons: NSStackView?
        if !actions.isEmpty {
            let stack = NSStackView(views: actions.map { action in
                AlertButton(action, isFilled: actions.count == 1 || action.kind != .normal)
            })
            stack.orientation = actions.count > 2 ? .vertical : .horizontal
            stack.alignment = actions.count > 2 ? .leading : .top
            stack.distribution = actions.count > 2 ? .fill : .fillEqually
            stack.spacing = DS.Padding.s
            rows.addArrangedSubview(stack)
            buttons = stack
        }

        super.init(
            rows,
            shape: .rounded(DS.Radius.l),
            padding: NSSize(width: DS.Padding.l, height: DS.Padding.l),
        )

        let fullWidth = widthAnchor.constraint(equalToConstant: Self.width)
        // A popover is narrower. Above what the texts ask for, below the window's own width, which must not give way to
        // a card.
        fullWidth.priority = .init(NSLayoutConstraint.Priority.dragThatCannotResizeWindow.rawValue - 10)
        NSLayoutConstraint.activate([
            fullWidth,
            widthAnchor.constraint(lessThanOrEqualToConstant: Self.width),
            icon.widthAnchor.constraint(equalToConstant: 49),
            icon.heightAnchor.constraint(equalToConstant: 49),
            titleLabel.widthAnchor.constraint(equalTo: rows.widthAnchor),
            messageLabel.widthAnchor.constraint(equalTo: rows.widthAnchor),
            progressBar.widthAnchor.constraint(equalTo: rows.widthAnchor),
        ])
        if let buttons {
            buttons.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
            // As wide as the card one above the other, as tall as the taller one side by side.
            for button in buttons.arrangedSubviews {
                (buttons.orientation == .vertical
                    ? button.widthAnchor.constraint(equalTo: buttons.widthAnchor)
                    : button.heightAnchor.constraint(equalTo: buttons.heightAnchor)).isActive = true
            }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityModal(true)
    }

    func show(title: String, message: String, progress: AlertProgress? = nil) {
        titleLabel.stringValue = title
        messageLabel.stringValue = message
        messageLabel.isHidden = message.isEmpty
        setAccessibilityLabel(title)
        spinner.isHidden = progress != .indeterminate
        if progress == .indeterminate {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        if case let .fraction(value) = progress {
            let isShown = !progressBar.isHidden && window != nil
            progressBar.isHidden = false
            progressBar.glide(to: value, animated: isShown)
        } else {
            progressBar.isHidden = true
        }
    }

    // MARK: - Keyboard

    override var acceptsFirstResponder: Bool {
        claimsFirstResponder
    }

    /// At once, so nothing typed while the card fades in reaches the terminal, and again whenever the window's keyboard
    /// goes to nobody: an alert over this card has left, or the find field has closed.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusChanges = window?.publisher(for: \.firstResponder)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.claimFirstResponder() }
        claimFirstResponder()
    }

    private func claimFirstResponder() {
        guard claimsFirstResponder, let window, window.firstResponder !== self, mayTakeKeyboard(of: window) else { return }
        window.makeFirstResponder(self)
    }

    private func mayTakeKeyboard(of window: NSWindow) -> Bool {
        if isOverEverything {
            return true
        }
        guard !AlertViewController.isShowing(in: window) else { return false }
        return window.firstResponder === window || window.firstResponder is LockableTerminalView
    }

    /// Every other key ends here, without a beep. Shortcuts with ⌘ or ⌃ have been through the menu bar by now, others
    /// have not.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty,
           event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\u{3}"
        {
            press(defaultAction, with: event)
        } else if event.isCancelKey {
            press(cancelAction, with: event)
        } else {
            MainMenu.perform(event)
        }
    }

    override func keyUp(with _: NSEvent) {}

    /// ⌘. is asked about here first, ahead of a menu command someone may have given it to.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard cancelAction != nil, event.type == .keyDown, event.isCancelKey else {
            return super.performKeyEquivalent(with: event)
        }
        press(cancelAction, with: event)
        return true
    }

    private func press(_ action: AlertAction?, with event: NSEvent) {
        guard let action, !event.isARepeat else { return }
        HeldKey.ignore(event)
        action.handler()
    }
}

private extension NSEvent {
    var isCancelKey: Bool {
        let modifiers = modifierFlags.intersection([.command, .control, .option, .shift])
        return switch charactersIgnoringModifiers {
        case "\u{1B}": modifiers.isEmpty
        // Some layouts have the period on ⇧.
        case ".": modifiers.subtracting(.shift) == .command
        default: false
        }
    }
}

/// A key that answered an alert is often still down once the alert is gone. Its repeats and its release are not for the
/// terminal, or whatever else has the keyboard by then.
@MainActor
enum HeldKey {
    private static var held: (key: UInt16, monitor: Any?)?

    static func ignore(_ press: NSEvent) {
        forget()
        held = (press.keyCode, NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            takes(event) ? nil : event
        })
    }

    static func takes(_ event: NSEvent) -> Bool {
        guard let held, event.keyCode == held.key else { return false }
        if event.type == .keyDown, event.isARepeat {
            return true
        }
        forget()
        // Down again without a release: that one went to another app.
        return event.type == .keyUp
    }

    private static func forget() {
        held?.monitor.map(NSEvent.removeMonitor)
        held = nil
    }
}

private final class AlertButton: NSButton {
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

extension NSProgressIndicator {
    /// Figures can arrive in bursts, seconds apart over a slow link: glide between them rather than jump.
    func glide(to value: Double, animated: Bool) {
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            doubleValue = value
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().doubleValue = value
        }
    }
}
