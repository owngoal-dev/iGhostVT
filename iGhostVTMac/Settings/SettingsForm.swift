//
//  SettingsForm.swift
//  iGhostVT
//

import AppKit

/// A pane's rows top to bottom at the pane's margins, groups of rows parted by separators.
final class SettingsForm: NSStackView {
    init(_ rows: [NSView], width: CGFloat = SettingsForm.width) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = DS.Padding.l
        edgeInsets = NSEdgeInsets(top: Self.margin, left: Self.margin, bottom: Self.margin, right: Self.margin)
        setHuggingPriority(.required, for: .vertical)
        // Left to its rows, a stack view gives up its side margins first.
        widthAnchor.constraint(equalToConstant: width + 2 * Self.margin).isActive = true
        for row in rows {
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static let margin = DS.Padding.xl
    /// Between the margins of a pane.
    static let width = SettingsPane.width - 2 * margin

    static func separator() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        return line
    }
}

/// A right-aligned label beside a control, with details below the control.
final class SettingsRow: NSView {
    /// Wide enough for the longest label in any language the app ships; a longer one wraps rather than pushing the
    /// controls. A sheet, which is narrower than a pane, has its own.
    static let paneLabelWidth: CGFloat = 116

    let details: NSStackView

    /// `control` and the label share a baseline, that of `baseline` where the control is made up of several.
    init(
        _ label: String.LocalizationValue,
        labelWidth: CGFloat = SettingsRow.paneLabelWidth,
        width: CGFloat = SettingsForm.width,
        control: NSView,
        baseline: NSView? = nil,
        details views: [NSView] = [],
    ) {
        details = NSStackView(views: views)
        super.init(frame: .zero)
        let label = Self.label(String(localized: label))
        label.preferredMaxLayoutWidth = labelWidth
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = DS.Padding.s
        details.setHuggingPriority(.required, for: .vertical)
        let contentWidth = width - labelWidth - DS.Padding.m
        for case let text as WrappingLabel in views + [control] {
            text.preferredMaxLayoutWidth = contentWidth
            text.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        }
        for view in [label, control, details] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let bottom = bottomAnchor.constraint(equalTo: topAnchor)
        bottom.priority = .defaultLow
        let detailsTop = details.topAnchor.constraint(equalTo: topAnchor)
        detailsTop.priority = .defaultLow
        let gap = views.isEmpty ? 0 : DS.Padding.s
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.widthAnchor.constraint(equalToConstant: labelWidth),
            label.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            control.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: DS.Padding.m),
            control.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            control.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            label.firstBaselineAnchor.constraint(equalTo: (baseline ?? control).firstBaselineAnchor),
            details.leadingAnchor.constraint(equalTo: control.leadingAnchor),
            details.widthAnchor.constraint(equalToConstant: contentWidth),
            details.topAnchor.constraint(greaterThanOrEqualTo: control.bottomAnchor, constant: gap),
            details.topAnchor.constraint(greaterThanOrEqualTo: label.bottomAnchor, constant: gap),
            detailsTop,
            details.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottom,
        ])
        (baseline ?? control).setAccessibilityTitleUIElement(label)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func label(_ text: String) -> WrappingLabel {
        let label = WrappingLabel(.body)
        label.stringValue = text
        label.alignment = .trailing
        return label
    }

    /// A value with a button after it.
    static func inline(_ views: NSView...) -> NSStackView {
        let row = NSStackView(views: views)
        row.alignment = .firstBaseline
        row.spacing = DS.Padding.s
        return row
    }
}

/// The bordered, rounded box a list or a text sits in.
final class SettingsTableFrame: NSView {
    init(_ content: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = DS.Radius.s
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    }

    static func stripe(_ index: Int) -> NSColor {
        index.isMultiple(of: 2) ? .clear : NSColor.alternatingContentBackgroundColors.last ?? .clear
    }
}

/// A plain filled background that keeps up with light and dark.
final class FilledView: NSView {
    var color: NSColor {
        didSet { needsDisplay = true }
    }

    private let radius: CGFloat

    init(_ color: NSColor, radius: CGFloat = 0) {
        self.color = color
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
    }
}

/// A scroll view that keeps its content at the top.
final class TopAlignedScrollView: NSScrollView {
    init(_ content: NSView) {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        contentView = FlippedClipView()
        contentView.drawsBackground = false
        documentView = content
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private final class FlippedClipView: NSClipView {
        override var isFlipped: Bool {
            true
        }

        /// A right-to-left language holds on to the right end of a page; the pages here fill the width or are code.
        override func setFrameSize(_ size: NSSize) {
            let left = frame.isEmpty ? 0 : bounds.minX
            super.setFrameSize(size)
            if bounds.minX != left {
                scroll(to: NSPoint(x: left, y: bounds.minY))
            }
        }

        override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
            var rect = super.constrainBoundsRect(proposed)
            if documentRect.width <= rect.width {
                rect.origin.x = 0
            }
            return rect
        }
    }
}

extension NSTextAlignment {
    @MainActor static var trailing: Self {
        NSApp.userInterfaceLayoutDirection == .rightToLeft ? .left : .right
    }
}
