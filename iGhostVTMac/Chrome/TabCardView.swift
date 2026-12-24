//
//  TabCardView.swift
//  iGhostVT
//

import AppKit
import Combine

/// A tab in the overview: its title over a picture of its terminal.
final class TabCardView: TabListItemView {
    static let radius = DS.Radius.l
    private static let headerPadding = NSSize(width: DS.Padding.m, height: DS.Padding.s)
    private static let previewHeight: CGFloat = 120
    private static let lineSpacing: CGFloat = 1
    private static let closeSize: CGFloat = 15

    static var headerHeight: CGFloat {
        ceil(DS.font(.captionEmphasis).boundingRectForFont.height) + lineSpacing
            + ceil(DS.font(.caption).boundingRectForFont.height) + headerPadding.height * 2
    }

    static var height: CGFloat {
        headerHeight + previewHeight
    }

    /// After a click has switched to the tab.
    var onSelect: () -> Void = {}

    /// The shadow falls outside the card, and everything in the card stays inside its corners.
    private let content = FlippedView()
    private let header = PlateView(
        radius: 0,
        fill: .dynamic(light: .black.withAlphaComponent(0.06), dark: .white.withAlphaComponent(0.06)),
    )
    private let border = PlateView(radius: radius)
    private let title = TabTitleLabel(.captionEmphasis)
    private let subtitle = TabSubtitleLabel()
    private let preview = TabPreviewView()
    private var pictures: AnyCancellable?

    override init(tabManager: TabManager, interface: WindowInterfaceState) {
        super.init(tabManager: tabManager, interface: interface)
        content.wantsLayer = true
        content.layer?.cornerCurve = .continuous
        content.layer?.cornerRadius = Self.radius
        content.layer?.masksToBounds = true
        content.addSubview(preview)
        content.addSubview(header)
        for view in [content, title, subtitle, lockBadge, closeButton, border] {
            addSubview(view)
        }
        title.alignToLeadingEdge()
        subtitle.alignToLeadingEdge()
        shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.15)
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = NSSize(width: 0, height: -3)
            return shadow
        }()
        activeStateDidChange()
    }

    override var dragImageRadius: CGFloat {
        Self.radius
    }

    override var closesOnMiddleClick: Bool {
        false
    }

    override func show(_ tab: TerminalTab) {
        super.show(tab)
        title.tab = tab
        subtitle.tab = tab
        pictures = tab.$previewImage.sink { [weak self, weak tab] image in
            self?.preview.text = image == nil ? tab?.snapshotPreview() ?? "" : ""
            self?.preview.image = image
        }
    }

    override func activeStateDidChange() {
        border.border = isActive
            ? .init(color: InterfaceAccent.color, width: 1.5)
            : .init(color: AppTheme.shared.hairlineColor, width: 1)
    }

    /// The theme changed.
    func updateColors() {
        content.layer?.backgroundColor = AppTheme.shared.backgroundColor.cgColor
        activeStateDidChange()
        preview.needsDisplay = true
    }

    override func updateLayer() {
        updateColors()
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func select() {
        super.select()
        onSelect()
    }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: Self.radius,
            cornerHeight: Self.radius,
            transform: nil,
        )
        content.frame = bounds
        border.frame = bounds
        let headerHeight = Self.headerHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        preview.frame = NSRect(
            x: 0,
            y: headerHeight,
            width: bounds.width,
            height: max(0, bounds.height - headerHeight),
        )
        let padding = Self.headerPadding, close = Self.closeSize
        var trailing = bounds.width - padding.width - close
        place(closeButton, leading: trailing, y: (headerHeight - close) / 2, width: close, height: close)
        if !lockBadge.isHidden {
            let size = lockBadge.intrinsicContentSize
            trailing -= DS.Padding.xs + size.width
            place(
                lockBadge,
                leading: trailing,
                y: (headerHeight - size.height) / 2,
                width: size.width,
                height: size.height,
            )
        }
        let width = trailing - DS.Padding.xs - padding.width
        let titleHeight = title.intrinsicContentSize.height, subtitleHeight = subtitle.intrinsicContentSize.height
        let top = (headerHeight - titleHeight - Self.lineSpacing - subtitleHeight) / 2
        place(title, leading: padding.width, y: top, width: width, height: titleHeight)
        place(
            subtitle,
            leading: padding.width,
            y: top + titleHeight + Self.lineSpacing,
            width: width,
            height: subtitleHeight,
        )
    }
}

/// The picture of a terminal, filling the card from its top-left corner whichever way the interface reads; its text
/// while there is no picture.
private final class TabPreviewView: FlippedView {
    private static let font = NSFont.monospacedSystemFont(ofSize: 5.4, weight: .regular)

    var text = "" {
        didSet { needsDisplay = true }
    }

    var image: NSImage? {
        didSet { needsDisplay = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsDisplay = true }
        super.setFrameSize(newSize)
    }

    override func draw(_: NSRect) {
        NSBezierPath(rect: bounds).addClip()
        if let image, image.size.width > 0, image.size.height > 0 {
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            image.draw(
                in: NSRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale),
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)],
            )
            return
        }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 1
        style.lineBreakMode = .byClipping
        style.baseWritingDirection = .leftToRight
        style.alignment = .left
        NSAttributedString(string: text, attributes: [
            .font: Self.font,
            .foregroundColor: AppTheme.shared.foregroundColor,
            .paragraphStyle: style,
        ]).draw(with: bounds.insetBy(dx: DS.Padding.s, dy: DS.Padding.s), options: .usesLineFragmentOrigin)
    }
}
