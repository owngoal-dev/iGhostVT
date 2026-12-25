//
//  StatusPills.swift
//  iGhostVT
//

import AppKit
import Combine

/// “Connecting…” beside a spinner, or a notice without one.
final class StatusPillView: GlassPanelView {
    let text: String
    let spins: Bool

    init(_ text: String, spins: Bool) {
        self.text = text
        self.spins = spins
        let label = StyledLabel(.labelEmphasis)
        label.stringValue = text
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [label])
        row.spacing = DS.Padding.s
        if spins {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            row.insertArrangedSubview(spinner, at: 0)
        }
        super.init(row, shape: .capsule, padding: NSSize(width: DS.Padding.l, height: DS.Padding.m))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(text)
        setAccessibilityChildren([])
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

/// A file on its way in or out of the terminal, with a way to stop it.
final class TransferPillView: GlassPanelView {
    private var info: ZmodemTransferInfo?
    private let icon = NSImageView()
    private let nameLabel = StyledLabel(.labelEmphasis)
    private let statusLabel = WrappingLabel(.detail, color: .secondaryLabelColor, lines: 2)
    private let progressBar = NSProgressIndicator()
    private let cancelButton: PillButton
    private var textSize: AnyCancellable?

    init(_ info: ZmodemTransferInfo, onCancel: @escaping () -> Void) {
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progressBar.style = .bar
        progressBar.controlSize = .small
        progressBar.maxValue = 1
        cancelButton = PillButton(symbol: "xmark.circle.fill", label: String(localized: "Cancel Transfer"), action: onCancel)
        let texts = NSStackView(views: [nameLabel, statusLabel, progressBar])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        let row = NSStackView(views: [icon, texts, cancelButton])
        row.spacing = DS.Padding.m
        for view in [icon, cancelButton] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        icon.setAccessibilityElement(false)
        super.init(row, shape: .capsule, padding: NSSize(width: DS.Padding.l, height: DS.Padding.m))
        NSLayoutConstraint.activate([
            texts.widthAnchor.constraint(equalToConstant: 169),
            nameLabel.widthAnchor.constraint(equalTo: texts.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: texts.widthAnchor),
            progressBar.widthAnchor.constraint(equalTo: texts.widthAnchor),
        ])
        textSize = DS.textSizeDidChange.sink { [weak self] in self?.scaleIcon() }
        scaleIcon()
        apply(info)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        info?.phase == .active ? super.hitTest(point) : nil
    }

    func show(_ info: ZmodemTransferInfo) {
        let changesShape = window != nil
            && (info.phase != self.info?.phase || info.isWaitingForConnection != self.info?.isWaitingForConnection)
        guard changesShape else { return apply(info) }
        DS.animate(.smooth) { [self] in
            apply(info)
            superview?.layoutSubtreeIfNeeded()
        }
    }

    private func apply(_ info: ZmodemTransferInfo) {
        self.info = info
        icon.image = NSImage(systemSymbolName: Self.symbol(for: info), accessibilityDescription: nil)
        icon.contentTintColor = Self.tint(for: info.phase)
        nameLabel.stringValue = info.name.isEmpty ? String(localized: "File") : info.name
        let status = Self.status(of: info)
        statusLabel.stringValue = status ?? ""
        statusLabel.isHidden = status == nil
        showProgress(status == nil ? info : nil)
        cancelButton.isHidden = info.phase != .active
    }

    private func showProgress(_ info: ZmodemTransferInfo?) {
        let isShown = !progressBar.isHidden && window != nil
        progressBar.isHidden = info == nil
        guard let info else { return progressBar.stopAnimation(nil) }
        if let total = info.total, total > 0 {
            let wasMoving = progressBar.isIndeterminate
            progressBar.stopAnimation(nil)
            progressBar.isIndeterminate = false
            progressBar.glide(to: min(1, Double(info.transferred) / Double(total)), animated: isShown && !wasMoving)
        } else {
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
        }
    }

    private func scaleIcon() {
        icon.symbolConfiguration = DS.symbolConfiguration(.body).applying(.init(scale: .large))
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

    private static func tint(for phase: ZmodemTransferPhase) -> NSColor {
        switch phase {
        case .active: .labelColor
        case .done: .systemGreen
        case .cancelled: .secondaryLabelColor
        case .failed: .systemOrange
        }
    }
}

private final class PillButton: NSButton {
    private let handler: () -> Void
    private var textSize: AnyCancellable?

    init(symbol: String, label: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        imagePosition = .imageOnly
        isBordered = false
        refusesFirstResponder = true
        contentTintColor = .labelColor
        target = self
        action = #selector(press)
        setAccessibilityLabel(label)
        textSize = DS.textSizeDidChange.sink { [weak self] in self?.scaleSymbol() }
        scaleSymbol()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func scaleSymbol() {
        symbolConfiguration = DS.symbolConfiguration(.body).applying(.init(scale: .large))
    }

    @objc private func press() {
        handler()
    }
}

private extension NSProgressIndicator {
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
