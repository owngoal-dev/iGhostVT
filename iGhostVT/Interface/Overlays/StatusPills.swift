//
//  StatusPills.swift
//  iGhostVT
//

import UIKit

/// “Connecting…” beside a spinner, or a notice without one.
final class StatusPillView: GlassPanelView {
    let text: String
    let spins: Bool

    init(_ text: String, spins: Bool) {
        self.text = text
        self.spins = spins
        let label = StyledLabel(.labelEmphasis)
        label.text = text
        label.textAlignment = .center
        label.numberOfLines = 0
        let row = UIStackView(arrangedSubviews: [label])
        row.alignment = .center
        row.spacing = DS.Padding.s
        if spins {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            row.insertArrangedSubview(spinner, at: 0)
        }
        super.init(
            row,
            glass: GlassView(shape: .capsule),
            insets: NSDirectionalEdgeInsets(
                top: DS.Padding.m,
                leading: DS.Padding.l,
                bottom: DS.Padding.m,
                trailing: DS.Padding.l,
            ),
        )
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityTraits = spins ? [.staticText, .updatesFrequently] : .staticText
    }
}

/// A file on its way in or out of the terminal, with a way to stop it.
final class TransferPillView: GlassPanelView {
    /// In the middle of a phone it grows in and shrinks away; in a corner it only fades.
    var growsIn = false

    private var info: ZmodemTransferInfo?
    private let icon = UIImageView()
    private let nameLabel = StyledLabel(.labelEmphasis)
    private let statusLabel = StyledLabel(.detail, color: .secondaryLabel)
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let cancelButton = TransferCancelButton(type: .system)

    init(_ info: ZmodemTransferInfo, onCancel: @escaping () -> Void) {
        nameLabel.lineBreakMode = .byTruncatingMiddle
        let texts = UIStackView(arrangedSubviews: [nameLabel, statusLabel, progressBar])
        texts.axis = .vertical
        texts.spacing = 3
        let row = UIStackView(arrangedSubviews: [icon, texts, cancelButton])
        row.alignment = .center
        row.spacing = DS.Padding.m
        for view in [icon, cancelButton] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        super.init(
            row,
            glass: GlassView(shape: .capsule, isInteractive: true),
            insets: NSDirectionalEdgeInsets(
                top: DS.Padding.m,
                leading: DS.Padding.l,
                bottom: DS.Padding.m,
                trailing: DS.Padding.l,
            ),
        )
        // Gives way only where a window is narrower than the pill.
        let width = texts.widthAnchor.constraint(equalToConstant: 220)
        width.priority = .defaultHigh
        width.isActive = true
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cancelButton.tintColor = .label
        cancelButton.accessibilityLabel = String(localized: "Cancel Transfer")
        cancelButton.addAction(UIAction { _ in onCancel() }, for: .primaryActionTriggered)
        scaleSymbols()
        show(info)
    }

    override func setShown(_ isShown: Bool) {
        super.setShown(isShown)
        transform = isShown || !growsIn ? .identity : CGAffineTransform(scaleX: 0.85, y: 0.85)
    }

    func show(_ info: ZmodemTransferInfo) {
        let changesShape = window != nil
            && (info.phase != self.info?.phase || info.isWaitingForConnection != self.info?.isWaitingForConnection)
        self.info = info
        guard changesShape else { return apply(info) }
        DS.animate(.smooth) { [self] in
            apply(info)
            superview?.layoutIfNeeded()
        }
    }

    private func apply(_ info: ZmodemTransferInfo) {
        let isActive = info.phase == .active
        icon.image = UIImage(systemName: Self.symbol(for: info))
        icon.tintColor = Self.tint(for: info.phase)
        nameLabel.text = info.name.isEmpty ? String(localized: "File") : info.name
        let status = Self.status(of: info)
        statusLabel.text = status
        statusLabel.isHidden = status == nil
        if case .failed = info.phase {
            statusLabel.numberOfLines = 2
        } else {
            statusLabel.numberOfLines = 1
        }
        let isShown = !progressBar.isHidden && window != nil
        progressBar.isHidden = status != nil
        if status == nil {
            progressBar.glide(to: Self.fraction(of: info), animated: isShown)
        }
        cancelButton.isHidden = !isActive
        isUserInteractionEnabled = isActive
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            scaleSymbols()
        }
    }

    private func scaleSymbols() {
        let symbols = UIImage.SymbolConfiguration(font: DS.font(.body), scale: .large)
        icon.preferredSymbolConfiguration = symbols
        cancelButton.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: symbols), for: .normal)
    }

    private static func fraction(of info: ZmodemTransferInfo) -> Double {
        guard let total = info.total, total > 0 else { return 0 }
        return min(1, Double(info.transferred) / Double(total))
    }

    /// Nil while the bar speaks for it.
    private static func status(of info: ZmodemTransferInfo) -> String? {
        switch info.phase {
        case .active: info.isWaitingForConnection ? String(localized: "Waiting for connection…") : nil
        case .done: info.direction == .download ? String(localized: "Saved") : String(localized: "Sent")
        case .cancelled: String(localized: "Cancelled")
        case let .failed(reason): reason
        }
    }

    private static func symbol(for info: ZmodemTransferInfo) -> String {
        switch info.phase {
        case .active: info.direction == .download ? "arrow.down.circle" : "arrow.up.circle"
        case .done: "checkmark.circle.fill"
        case .cancelled: "xmark.circle"
        case .failed: "exclamationmark.circle.fill"
        }
    }

    private static func tint(for phase: ZmodemTransferPhase) -> UIColor {
        switch phase {
        case .active: .label
        case .done: .systemGreen
        case .cancelled: .secondaryLabel
        case .failed: .systemOrange
        }
    }
}

/// Answers a finger well beyond the small symbol it draws.
private final class TransferCancelButton: UIButton {
    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        bounds.insetBy(dx: -DS.Padding.m, dy: -DS.Padding.m).contains(point)
    }
}

private extension UIProgressView {
    /// Figures can arrive in bursts, seconds apart over a slow link: glide between them rather than jump.
    func glide(to value: Double, animated: Bool) {
        guard animated else { return setProgress(Float(value), animated: false) }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.setProgress(Float(value), animated: true)
        }
    }
}
