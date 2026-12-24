//
//  ChromeControls.swift
//  iGhostVT
//

import AppKit
import Combine

/// Holds other views, placed from the top.
class FlippedView: NSView {
    override var isFlipped: Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }
}

/// A symbol in one of the interface's text roles; it follows the interface text size and never takes a click.
final class GlyphView: NSImageView {
    private let role: DS.TextRole
    private let scale: NSImage.SymbolScale
    private var textSize: AnyCancellable?
    private(set) var symbol: String

    init(_ symbol: String, role: DS.TextRole, scale: NSImage.SymbolScale = .medium, color: NSColor = .labelColor) {
        self.symbol = symbol
        self.role = role
        self.scale = scale
        super.init(frame: .zero)
        contentTintColor = color
        imageScaling = .scaleNone
        setAccessibilityElement(false)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        resize()
        textSize = UserDefaults.observeChanges({ UserDefaults.standard.integer(forKey: InterfaceTextSize.key) }) {
            [weak self] _ in self?.resize()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The whole picture. An image view goes by the part of a symbol that lines up with text, and cuts off the rest.
    override var intrinsicContentSize: NSSize {
        image?.size ?? .zero
    }

    override var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsetsZero
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    func setSymbol(_ name: String, animated: Bool) {
        guard name != symbol else { return }
        symbol = name
        guard animated, window != nil, let picture = picture() else { return resize() }
        if #available(macOS 14.0, *) {
            setSymbolImage(picture, contentTransition: .replace)
        } else {
            crossfade()
            image = picture
        }
    }

    private func resize() {
        image = picture()
    }

    private func picture() -> NSImage? {
        let font = DS.font(role)
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        let weight = NSFont.Weight(traits?[.weight] as? CGFloat ?? 0)
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: weight, scale: scale))
    }
}

/// A borderless button drawn by its subviews, which dim while it is pressed. It never takes the keyboard from the
/// terminal.
class PlainButton: NSButton {
    var onPress: () -> Void

    init(label: String, onPress: @escaping () -> Void = {}) {
        self.onPress = onPress
        super.init(frame: .zero)
        title = ""
        isBordered = false
        imagePosition = .noImage
        setButtonType(.momentaryChange)
        refusesFirstResponder = true
        wantsLayer = true
        target = self
        action = #selector(pressed)
        setAccessibilityLabel(label)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsetsZero
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        let alpha: CGFloat = isEnabled ? (isHighlighted ? 0.5 : 1) : 0.3
        for view in subviews where view.alphaValue != alpha {
            view.alphaValue = alpha
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    @objc private func pressed() {
        onPress()
    }
}

/// One small symbol to press; the whole of its frame takes the click.
final class GlyphButton: PlainButton {
    let glyph: GlyphView

    init(
        _ symbol: String,
        role: DS.TextRole = .captionEmphasis,
        color: NSColor = .secondaryLabelColor,
        label: String,
        onPress: @escaping () -> Void = {},
    ) {
        glyph = GlyphView(symbol, role: role, color: color)
        super.init(label: label, onPress: onPress)
        addSubview(glyph)
    }

    override func layout() {
        super.layout()
        glyph.frame = bounds
    }
}

/// A rounded plate. Its dynamic colors are resolved again whenever the appearance changes.
final class PlateView: NSView {
    struct Border {
        var color: NSColor
        var width: CGFloat
        var dash: [NSNumber]?
    }

    var fill: NSColor? {
        didSet { needsDisplay = true }
    }

    var border: Border? {
        didSet { needsDisplay = true }
    }

    /// nil rounds the ends into a capsule.
    var radius: CGFloat? {
        didSet { needsLayout = true }
    }

    private let outline = CAShapeLayer()

    init(radius: CGFloat? = nil, fill: NSColor? = nil) {
        self.radius = radius
        self.fill = fill
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerCurve = .continuous
        outline.fillColor = nil
        layer?.addSublayer(outline)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        layer?.backgroundColor = fill?.cgColor
        outline.strokeColor = border?.color.cgColor
        outline.lineWidth = border?.width ?? 0
        outline.lineDashPattern = border?.dash
        traceOutline()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = cornerRadius
        traceOutline()
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    private var cornerRadius: CGFloat {
        radius ?? min(bounds.width, bounds.height) / 2
    }

    private func traceOutline() {
        guard let border, bounds.width > border.width, bounds.height > border.width else {
            outline.path = nil
            return
        }
        let inset = border.width / 2
        let corner = max(0, cornerRadius - inset)
        outline.frame = bounds
        outline.path = CGPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset),
            cornerWidth: corner,
            cornerHeight: corner,
            transform: nil,
        )
    }
}

extension NSColor {
    /// The text color, much thinner. `withAlphaComponent` alone keeps the color of the appearance it was called under.
    static func label(alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var color = NSColor.labelColor
            appearance.performAsCurrentDrawingAppearance {
                color = NSColor.labelColor.usingColorSpace(.sRGB)?.withAlphaComponent(alpha) ?? color
            }
            return color
        }
    }
}

extension NSTextField {
    /// Natural alignment goes by the language of the text itself; a name belongs at the leading edge in any language.
    func alignToLeadingEdge() {
        alignment = isRightToLeft ? .right : .left
    }
}

extension NSView {
    var isRightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// Places a subview by its distance from the leading edge, on whole pixels. The width of a label is that of its
    /// text, as `intrinsicContentSize` has it; the cell's own margins go outside.
    func place(_ view: NSView, leading: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        let x = isRightToLeft ? bounds.width - leading - width : leading
        let rect = NSRect(x: x, y: y, width: max(0, width), height: max(0, height))
        view.frame = view.frame(forAlignmentRect: backingAlignedRect(rect, options: .alignAllEdgesNearest))
    }

    /// Fades from what this view shows now to what it shows after the current change. It is one pass over the layer, so
    /// an interrupted fade can never leave the view itself see-through.
    func crossfade(duration: TimeInterval = 0.25) {
        guard window != nil else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = duration
        layer?.add(fade, forKey: "crossfade")
    }

    /// Fades a control in or out. `isShown` is asked again at the end: the answer may have changed under the fade.
    func fade(shown isShown: @autoclosure @escaping () -> Bool, animated: Bool, with spring: DS.Spring = .smooth) {
        let shows = isShown()
        guard animated, window != nil, shows == isHidden || (shows && alphaValue < 1) else {
            alphaValue = 1
            isHidden = !shows
            return
        }
        if shows, isHidden {
            alphaValue = 0
            isHidden = false
        }
        DS.animate(spring, { self.alphaValue = shows ? 1 : 0 }, completion: { [weak self] in
            guard let self else { return }
            alphaValue = 1
            isHidden = !isShown()
        })
    }
}

extension TabMotion {
    var spring: DS.Spring {
        switch self {
        case .structure: .structure
        case .smooth: .smooth
        }
    }

    /// Runs `changes` with the motion the model asked for, or at once.
    @MainActor
    static func run(_ motion: TabMotion?, _ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        guard let motion else {
            changes()
            completion?()
            return
        }
        DS.animate(motion.spring, changes, completion: completion)
    }
}
