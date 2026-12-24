//
//  PickerListView.swift
//  iGhostVT
//

import AppKit

/// One line of a list in the new-tab popover.
struct PickerItem {
    enum Kind {
        case header
        /// Why there is nothing to pick, or not everything. Alone, it stands in the middle.
        case note(isAlone: Bool)
        case choice
    }

    let id: String
    let kind: Kind
    let title: String
    var symbol = ""
    var detail = ""
    /// Digits line up in a column of counts.
    var detailIsCount = false
    var isChecked = false
    var isEnabled = true
    /// Shown quietly, though it can be picked.
    var isQuiet = false
    var emphasizesHighlight = false
    var spokenDetail: String?
}

/// Lines to pick from with the pointer; the popover's search field moves the highlight for the keyboard. Nothing in it
/// takes the keyboard from that field.
final class PickerListView: FlippedView {
    static let rowHeight: CGFloat = 25
    private static let spacing: CGFloat = 1.5
    private static let margin = DS.Padding.s

    var onPick: (String) -> Void = { _ in }
    /// The pointer moved onto a choice. nil where resting on one does nothing.
    var onHover: ((String) -> Void)?

    /// Keeps the lines clear of a scroller that is always there.
    private let scrollerMargin: CGFloat
    private var items: [PickerItem] = []
    private var lines: [String: PickerLineView] = [:]
    private var pressed: String?

    init(scrollerMargin: CGFloat) {
        self.scrollerMargin = scrollerMargin
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self,
        ))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Lines

    func show(_ items: [PickerItem], highlighted: String?) {
        self.items = items
        var unused = lines
        for item in items {
            let line = unused.removeValue(forKey: item.id) ?? {
                let line = PickerLineView()
                line.onPress = { [weak self] in self?.onPick(item.id) }
                lines[item.id] = line
                addSubview(line)
                return line
            }()
            line.show(item, isHighlighted: item.id == highlighted)
        }
        for (id, line) in unused {
            lines[id] = nil
            line.removeFromSuperview()
        }
        setAccessibilityChildren(items.compactMap { lines[$0.id] })
        needsLayout = true
    }

    static func height(of items: [PickerItem]) -> CGFloat {
        items.reduce(margin * 2 - (items.isEmpty ? 0 : spacing)) { $0 + PickerLineView.height(of: $1) + spacing }
    }

    override func layout() {
        super.layout()
        var y = Self.margin
        let width = bounds.width - Self.margin * 2 - scrollerMargin
        for item in items {
            let height = PickerLineView.height(of: item)
            if let line = lines[item.id] {
                place(line, leading: Self.margin, y: y, width: width, height: height)
            }
            y += height + Self.spacing
        }
    }

    func scrollToLine(_ id: String) {
        layoutSubtreeIfNeeded()
        guard let line = lines[id] else { return }
        scrollToVisible(line.frame.insetBy(dx: 0, dy: -Self.margin))
    }

    // MARK: - Pointer

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseMoved(with event: NSEvent) {
        if let onHover, let id = choice(under: event) {
            onHover(id)
        }
    }

    override func mouseDown(with event: NSEvent) {
        pressed = choice(under: event)
    }

    override func mouseUp(with event: NSEvent) {
        let id = pressed
        pressed = nil
        if let id, id == choice(under: event) {
            onPick(id)
        }
    }

    private func choice(under event: NSEvent) -> String? {
        let point = convert(event.locationInWindow, from: nil)
        return items.first { item in
            guard case .choice = item.kind, item.isEnabled else { return false }
            return lines[item.id]?.frame.contains(point) == true
        }?.id
    }
}

private final class PickerLineView: FlippedView {
    private static let symbolWidth: CGFloat = 15
    private static let padding = DS.Padding.m

    var onPress: () -> Void = {}
    private var item: PickerItem?
    private var isHighlighted = false
    private let highlight = PlateView(radius: DS.Radius.s, fill: .selectionFill)
    private var symbol: GlyphView?
    private var title = StyledLabel(.label)
    private var titleRole = DS.TextRole.label
    private let detail = StyledLabel(.caption, color: .secondaryLabelColor)
    private lazy var check = GlyphView("checkmark", role: .captionEmphasis, color: .controlAccentColor)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for view in [highlight, title, detail] {
            addSubview(view)
        }
        detail.lineBreakMode = .byTruncatingHead
        setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    static func height(of item: PickerItem) -> CGFloat {
        switch item.kind {
        case .header:
            DS.Padding.m + lineHeight(.captionEmphasis) + DS.Padding.xs
        case let .note(isAlone):
            lineHeight(.label) + (isAlone ? DS.Padding.xl : DS.Padding.s) * 2
        case .choice:
            PickerListView.rowHeight
        }
    }

    private static func lineHeight(_ role: DS.TextRole) -> CGFloat {
        ceil(DS.font(role).boundingRectForFont.height)
    }

    func show(_ item: PickerItem, isHighlighted: Bool) {
        self.item = item
        self.isHighlighted = isHighlighted
        highlight.isHidden = !isHighlighted
        alphaValue = item.isEnabled ? 1 : 0.4

        let role: DS.TextRole = switch item.kind {
        case .header: .captionEmphasis
        case .note: .label
        case .choice: isHighlighted && item.emphasizesHighlight ? .labelEmphasis : .label
        }
        if role != titleRole {
            title.removeFromSuperview()
            title = StyledLabel(role)
            titleRole = role
            addSubview(title)
        }
        title.stringValue = item.title
        let isChoice = if case .choice = item.kind {
            true
        } else {
            false
        }
        title.textColor = isChoice && !item.isQuiet ? .labelColor : .secondaryLabelColor
        if item.symbol != symbol?.symbol ?? "" {
            symbol?.removeFromSuperview()
            symbol = item.symbol.isEmpty ? nil : GlyphView(item.symbol, role: .label, color: .secondaryLabelColor)
            symbol.map(addSubview)
        }
        // The scopes' symbols are as dark as their names; those of the results stay behind theirs.
        symbol?.contentTintColor = item.emphasizesHighlight && !item.isQuiet ? .labelColor : .secondaryLabelColor
        detail.stringValue = item.detail
        detail.isHidden = item.detail.isEmpty
        if item.detailIsCount {
            detail.font = .monospacedDigitSystemFont(ofSize: DS.font(.caption).pointSize, weight: .regular)
        }
        if item.isChecked {
            addSubview(check)
        } else if check.superview != nil {
            check.removeFromSuperview()
        }
        setAccessibilityRole(isChoice ? .button : .staticText)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        highlight.frame = bounds
        guard let item else { return }
        let titleSize = title.intrinsicContentSize
        func center(_ view: NSView, _ leading: CGFloat, width: CGFloat) {
            let height = view.intrinsicContentSize.height
            place(view, leading: leading, y: (bounds.height - height) / 2, width: width, height: height)
        }
        switch item.kind {
        case .header:
            title.alignToLeadingEdge()
            let y = bounds.height - DS.Padding.xs - titleSize.height
            place(
                title,
                leading: Self.padding,
                y: y,
                width: bounds.width - Self.padding * 2,
                height: titleSize.height,
            )
        case let .note(isAlone):
            title.alignToLeadingEdge()
            if isAlone { title.alignment = .center }
            center(title, Self.padding, width: bounds.width - Self.padding * 2)
        case .choice:
            var leading = Self.padding
            var trailing = bounds.width - Self.padding
            if let symbol {
                place(symbol, leading: leading, y: 0, width: Self.symbolWidth, height: bounds.height)
                leading += Self.symbolWidth + DS.Padding.s
            }
            if item.isChecked {
                let width = check.intrinsicContentSize.width
                center(check, trailing - width, width: width)
                trailing -= width + DS.Padding.s
            }
            let width = min(ceil(titleSize.width), trailing - leading)
            center(title, leading, width: width)
            let detailWidth = min(
                ceil(detail.intrinsicContentSize.width),
                trailing - leading - width - DS.Padding.s,
            )
            center(detail, trailing - max(0, detailWidth), width: max(0, detailWidth))
        }
    }

    // MARK: - VoiceOver

    override func accessibilityLabel() -> String? {
        item?.title
    }

    override func accessibilityValue() -> Any? {
        guard let item else { return nil }
        let parts = [
            item.spokenDetail ?? item.detail,
            item.isChecked ? String(localized: "Already Open in This Window") : "",
        ]
        let spoken = parts.filter { !$0.isEmpty }.joined(separator: ", ")
        return spoken.isEmpty ? nil : spoken
    }

    override func isAccessibilitySelected() -> Bool {
        isHighlighted
    }

    override func isAccessibilityEnabled() -> Bool {
        item?.isEnabled ?? false
    }

    override func accessibilityPerformPress() -> Bool {
        guard let item, item.isEnabled, case .choice = item.kind else { return false }
        onPress()
        return true
    }
}
