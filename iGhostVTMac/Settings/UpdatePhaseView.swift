//
//  UpdatePhaseView.swift
//  iGhostVT
//

import AppKit

/// How far along a device's update is. An outcome with more to say says it in an alert when clicked.
final class UpdatePhaseView: NSStackView {
    var isSelected = false {
        didSet { tint() }
    }

    /// What one phase looks like. Without a tint it takes the row's dim colour, and its icon that of the text.
    private struct Look {
        var symbol: String?
        var text = ""
        var spins = false
        var fraction: Double?
        var tint: NSColor?
        var iconTint: NSColor?
        var toolTip: String?
        var spoken: String?
        var explanation: (title: String, message: String)?
    }

    private var look = Look()
    private let spinner = NSProgressIndicator()
    private let icon = NSImageView()
    private let bar = RowProgressBar()
    private let label = StyledLabel(.detail)

    init() {
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.widthAnchor.constraint(equalToConstant: 14).isActive = true
        spinner.heightAnchor.constraint(equalToConstant: 14).isActive = true
        icon.symbolConfiguration = DS.symbolConfiguration(.detail)
        icon.setAccessibilityElement(false)
        label.font = .monospacedDigitSystemFont(ofSize: DS.font(.detail).pointSize, weight: .regular)
        label.alignment = .trailing
        setViews([spinner, icon, bar, label], in: .leading)
        spacing = 4
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ phase: HostUpdateBatch.Phase?, hostName: String) {
        guard let phase else { return spinner.stopAnimation(nil) }
        look = Self.look(of: phase, hostName: hostName)
        spinner.isHidden = !look.spins
        if look.spins {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        icon.isHidden = look.symbol == nil
        icon.image = look.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        bar.isHidden = look.fraction == nil
        bar.fraction = look.fraction ?? 0
        label.stringValue = look.text
        toolTip = look.toolTip
        setAccessibilityElement(true)
        setAccessibilityRole(look.explanation == nil ? .staticText : .button)
        setAccessibilityLabel(look.spoken ?? look.text)
        setAccessibilityValue(look.spoken == nil ? nil : look.text)
        setAccessibilityChildren([])
        tint()
    }

    private func tint() {
        let dim: NSColor = isSelected ? .white.withAlphaComponent(0.75) : .secondaryLabelColor
        let color = look.tint.map { isSelected ? .white : $0 } ?? dim
        label.textColor = color
        icon.contentTintColor = look.iconTint.map { isSelected ? .white : $0 } ?? color
        bar.color = isSelected ? .white : .controlAccentColor
    }

    // MARK: - More to say

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard look.explanation != nil else { return super.hitTest(point) }
        return super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        if look.explanation == nil {
            super.mouseDown(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard look.explanation != nil else { return super.mouseUp(with: event) }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            explain()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard look.explanation != nil else { return false }
        explain()
        return true
    }

    private func explain() {
        guard let explanation = look.explanation else { return }
        AlertViewController(
            content: AlertContent(title: explanation.title, message: explanation.message),
            actions: [AlertAction("Done", kind: .highlighted)],
        ).present(in: window)
    }

    // MARK: - Phases

    private static func look(of phase: HostUpdateBatch.Phase, hostName: String) -> Look {
        switch phase {
        case .checking:
            Look(text: String(localized: "Checking…"), spins: true)
        case let .upToDate(version):
            Look(
                symbol: "checkmark.circle",
                text: String(localized: "Up to date"),
                toolTip: String(localized: "iGhostVT \(version) is the latest version."),
            )
        case let .available(version):
            Look(
                symbol: "arrow.down.circle",
                text: String(localized: "\(version) available"),
                tint: .controlAccentColor,
            )
        case let .unsupported(message):
            Look(
                symbol: "info.circle",
                text: String(localized: "Can’t update from here"),
                explanation: explanation(String(localized: "Updates Not Available"), message),
            )
        case let .downloading(version, fraction):
            Look(
                text: fraction.formatted(.percent.precision(.fractionLength(0))),
                fraction: min(max(fraction, 0), 1),
                spoken: String(localized: "Downloading iGhostVT \(version)"),
            )
        case .verifying:
            Look(text: String(localized: "Verifying…"), spins: true)
        case .installing:
            Look(text: String(localized: "Installing…"), spins: true)
        case .restarting:
            Look(text: String(localized: "Restarting…"), spins: true)
        case let .updated(version):
            Look(
                symbol: "checkmark.circle.fill",
                text: String(localized: "Updated to \(version)"),
                iconTint: .systemGreen,
            )
        case let .unconfirmed(version, keepsSessions):
            Look(
                symbol: "info.circle",
                text: String(localized: "Update sent (status)"),
                explanation: explanation(
                    String(localized: "Update Sent"),
                    keepsSessions
                        ? String(localized: "\(hostName) stopped answering while it installed iGhostVT \(version). It is most likely restarting iGhostVT.")
                        : String(localized: "\(hostName) stopped answering while it installed iGhostVT \(version). It is most likely restarting iGhostVT; open new terminals once it is back."),
                ),
            )
        case let .failed(message):
            Look(
                symbol: "exclamationmark.triangle.fill",
                text: String(localized: "Failed"),
                tint: .systemRed,
                explanation: explanation(String(localized: "Unable to Install the Update"), message),
            )
        }
    }

    private static func explanation(_ title: String, _ message: String) -> (title: String, message: String)? {
        message.isEmpty ? nil : (title, message)
    }
}

/// White on a selected row, where the system's bar would be accent on accent.
private final class RowProgressBar: NSView {
    var fraction = 0.0 {
        didSet { needsDisplay = true }
    }

    var color = NSColor.controlAccentColor {
        didSet { needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 74, height: 4)
    }

    override func draw(_: NSRect) {
        let track = NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2)
        color.withAlphaComponent(0.25).setFill()
        track.fill()
        var done = bounds
        done.size.width *= fraction
        if userInterfaceLayoutDirection == .rightToLeft {
            done.origin.x = bounds.maxX - done.width
        }
        color.setFill()
        NSBezierPath(roundedRect: done, xRadius: 2, yRadius: 2).fill()
    }
}
