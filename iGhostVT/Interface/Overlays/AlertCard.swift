//
//  AlertCard.swift
//  iGhostVT
//

import UIKit

/// The glass card of an alert (`AlertViewController`) and of a terminal that cannot be used (`SessionStatusView`).
/// While it is up it is the first responder: the terminal gives up its keyboard and Return presses the default button.
final class AlertCard: GlassPanelView {
    static let backdropColor = UIColor.black.withAlphaComponent(0.25)
    private static let width: CGFloat = 350

    /// Cards of tabs behind stay in place; only the one in front may take the keyboard.
    var claimsFirstResponder: Bool {
        didSet {
            guard claimsFirstResponder != oldValue else { return }
            if claimsFirstResponder {
                claimFirstResponder()
            } else if isFirstResponder {
                _ = resignFirstResponder()
            }
        }
    }

    private let defaultAction: AlertAction?
    private var isHandlingReturn = false

    private let titleLabel = StyledLabel(.title)
    private let messageLabel = StyledLabel(.detail)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let progressBar = UIProgressView(progressViewStyle: .default)

    init(actions: [AlertAction], claimsFirstResponder: Bool = true) {
        assert(actions.filter { $0.kind == .highlighted }.count <= 1, "an alert highlights one action at most")
        defaultAction = actions.defaultAction
        self.claimsFirstResponder = claimsFirstResponder

        let icon = UIImageView(image: UIImage(named: "AlertIcon"))
        icon.contentMode = .scaleAspectFill
        icon.clipsToBounds = true
        icon.layer.cornerRadius = DS.Radius.m
        icon.layer.cornerCurve = .continuous

        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits.insert(.header)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 6

        let text = UIStackView(arrangedSubviews: [icon, titleLabel, messageLabel, spinner, progressBar])
        text.axis = .vertical
        text.alignment = .center
        text.spacing = DS.Padding.l

        // Scrolls only where the card outgrows its window, large text on a phone held sideways: the buttons stay.
        let scroll = UIScrollView()
        scroll.addSubview(text, insets: .zero)

        let rows = UIStackView(arrangedSubviews: [scroll])
        rows.axis = .vertical
        rows.spacing = DS.Padding.l
        if !actions.isEmpty {
            let buttons = UIStackView(arrangedSubviews: actions.map { action in
                AlertButton(action, isFilled: actions.count == 1 || action.kind != .normal)
            })
            buttons.axis = actions.count > 2 ? .vertical : .horizontal
            buttons.distribution = actions.count > 2 ? .fill : .fillEqually
            buttons.spacing = DS.Padding.s
            rows.addArrangedSubview(buttons)
        }

        let padding = DS.Padding.l
        super.init(
            rows,
            glass: GlassView(shape: .rounded(DS.Radius.l), look: .card),
            insets: NSDirectionalEdgeInsets(top: padding, leading: padding, bottom: padding, trailing: padding),
        )

        let wholeText = scroll.heightAnchor.constraint(equalTo: text.heightAnchor)
        // Gives way before a button's caption does.
        wholeText.priority = UILayoutPriority(500)
        let fullWidth = widthAnchor.constraint(equalToConstant: Self.width)
        fullWidth.priority = UILayoutPriority(Self.limit.rawValue - 1)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(lessThanOrEqualToConstant: Self.width),
            fullWidth,
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.heightAnchor.constraint(equalToConstant: 64),
            titleLabel.widthAnchor.constraint(equalTo: text.widthAnchor),
            messageLabel.widthAnchor.constraint(equalTo: text.widthAnchor),
            progressBar.widthAnchor.constraint(equalTo: text.widthAnchor),
            text.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            wholeText,
        ])
        accessibilityViewIsModal = true
        // Whatever covered the card of a terminal took the focus, and nobody else gives it back.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(alertDidDisappear),
            name: AlertViewController.didDisappear,
            object: nil,
        )
    }

    func show(title: String, message: String, progress: AlertProgress? = nil) {
        titleLabel.text = title
        messageLabel.text = message
        messageLabel.isHidden = message.isEmpty
        spinner.isHidden = progress != .indeterminate
        if progress == .indeterminate {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        if case let .fraction(value) = progress {
            let isShown = !progressBar.isHidden && window != nil
            progressBar.isHidden = false
            progressBar.glide(to: value, animated: isShown)
        } else {
            progressBar.isHidden = true
        }
    }

    // MARK: - First responder

    override var canBecomeFirstResponder: Bool {
        claimsFirstResponder
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            claimFirstResponder()
        }
    }

    /// At once, so nothing typed while the card fades in reaches the terminal, and again a turn later, in case something
    /// else took the focus in the round the card appeared in.
    private func claimFirstResponder() {
        takeFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.takeFirstResponder() }
    }

    @objc private func alertDidDisappear() {
        claimFirstResponder()
    }

    private func takeFirstResponder() {
        guard claimsFirstResponder, !isFirstResponder, isInFrontmostPresentation else { return }
        becomeFirstResponder()
    }

    /// A card in a terminal must not fight the alert presented over it.
    private var isInFrontmostPresentation: Bool {
        guard let window, var top = window.rootViewController else { return false }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top.viewIfLoaded.map(isDescendant(of:)) ?? false
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, claimsFirstResponder {
            DispatchQueue.main.async { [weak self] in self?.takeFirstResponder() }
        }
        return resigned
    }

    override var keyCommands: [UIKeyCommand]? {
        let command = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(fireReturn))
        command.wantsPriorityOverSystemBehavior = true
        return [command]
    }

    /// Everything but Return goes to `UIApplication`, past the window, which would hand typed keys to the terminal.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if isUnmodifiedReturn(presses) {
            fireReturn()
        } else {
            UIApplication.shared.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard !isUnmodifiedReturn(presses) else { return }
        UIApplication.shared.pressesEnded(presses, with: event)
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        UIApplication.shared.pressesChanged(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        UIApplication.shared.pressesCancelled(presses, with: event)
    }

    private func isUnmodifiedReturn(_ presses: Set<UIPress>) -> Bool {
        presses.contains { press in
            guard let key = press.key,
                  key.modifierFlags.subtracting([.numericPad, .alphaShift]).isEmpty
            else { return false }
            return key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter
        }
    }

    /// One press can arrive both as the key command and as a press.
    @objc private func fireReturn() {
        guard !isHandlingReturn else { return }
        isHandlingReturn = true
        defaultAction?.handler()
        DispatchQueue.main.async { [weak self] in
            self?.isHandlingReturn = false
        }
    }
}

private final class AlertButton: UIButton {
    private let caption: StyledLabel
    private let isFilled: Bool

    init(_ action: AlertAction, isFilled: Bool) {
        self.isFilled = isFilled
        caption = StyledLabel(isFilled ? .controlEmphasis : .body, color: .white)
        super.init(frame: .zero)
        caption.text = action.title
        caption.textAlignment = .center
        caption.numberOfLines = 0
        caption.isAccessibilityElement = false
        let padding = DS.Padding.s
        addSubview(
            caption,
            insets: NSDirectionalEdgeInsets(top: padding, leading: padding, bottom: padding, trailing: padding),
        )
        layer.cornerRadius = DS.Radius.m
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        accessibilityLabel = action.title
        addAction(UIAction { _ in action.handler() }, for: .primaryActionTriggered)
        paint()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The caption alone sizes the button, over as many lines as it takes.
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.75 : 1 }
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        paint()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        paint()
    }

    private func paint() {
        caption.textColor = isFilled ? .white : tintColor
        backgroundColor = isFilled ? tintColor : .clear
        layer.borderColor = tintColor.resolvedColor(with: traitCollection).cgColor
    }
}

extension UIProgressView {
    /// Figures can arrive in bursts, seconds apart over a slow link: glide between them rather than jump.
    func glide(to value: Double, animated: Bool) {
        guard animated else { return setProgress(Float(value), animated: false) }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.setProgress(Float(value), animated: true)
        }
    }
}
