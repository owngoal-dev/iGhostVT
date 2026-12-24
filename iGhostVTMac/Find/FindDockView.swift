//
//  FindDockView.swift
//  iGhostVT
//

import AppKit
import Combine

/// The find bar of the active tab, floating over the bottom of its terminal. It stays in place and only hides, so its
/// field never disappears while it has the keyboard.
final class FindDockView: NSView {
    static let height: CGFloat = 34
    private static let stepSize: CGFloat = 31

    /// The active tab's search; each tab keeps its own.
    var search: TerminalSearch? {
        willSet {
            // The field is about to be another tab's. What was typed or half composed in it stays with this one.
            if newValue !== search { query.field.endEditing() }
        }
        didSet {
            guard search !== oldValue else { return }
            oldValue?.isEditing = false
            observe()
        }
    }

    private let closeButton = GlyphButton(
        "xmark",
        role: .control,
        color: .labelColor,
        label: String(localized: "Close"),
    )
    private let query = FindQueryView()
    private let olderButton = GlyphButton(
        "chevron.up",
        role: .label,
        color: .labelColor,
        label: String(localized: "Find Next"),
    )
    private let newerButton = GlyphButton(
        "chevron.down",
        role: .label,
        color: .labelColor,
        label: String(localized: "Find Previous"),
    )
    private let steps = FlippedView()
    private let closeGlass = GlassView(shape: .capsule, floatsOverContent: true)
    private let queryGlass = GlassView(shape: .capsule, floatsOverContent: true)
    private let stepsGlass = GlassView(shape: .capsule, floatsOverContent: true)
    private var observations: Set<AnyCancellable> = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        closeGlass.contentView = closeButton
        queryGlass.contentView = query
        steps.addSubview(olderButton)
        steps.addSubview(newerButton)
        stepsGlass.contentView = steps
        for view in [closeGlass, queryGlass, stepsGlass] {
            addSubview(view)
        }
        closeButton.onPress = { [weak self] in self?.search?.dismiss() }
        olderButton.onPress = { [weak self] in self?.search?.navigate(.older) }
        newerButton.onPress = { [weak self] in self?.search?.navigate(.newer) }
        query.field.onEdit = { [weak self] in self?.search?.edit($0) }
        query.field.onCommand = { [weak self] in self?.perform($0) ?? false }
        query.field.onFocusChange = { [weak self] isFocused in
            self?.search?.isEditing = isFocused
            self?.query.isEditing = isFocused
        }
        query.onPickRecent = { [weak self] in self?.search?.search(for: $0) }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    // MARK: - The search

    private func observe() {
        observations = []
        guard let search else { return setShown(false, animated: false) }
        var isSwitching = true
        search.$query.sink { [weak self] text in
            guard let self else { return }
            query.field.show(text)
            query.updateClearButton()
            olderButton.isEnabled = !text.isEmpty
            newerButton.isEnabled = !text.isEmpty
        }.store(in: &observations)
        search.$isPresented.removeDuplicates().sink { [weak self] shows in
            self?.setShown(shows, animated: !isSwitching)
        }.store(in: &observations)
        Publishers.CombineLatest3(search.$showsNoResults, search.$total, search.$selected)
            .sink { [weak self] in self?.query.showStatus(Self.status(showsNoResults: $0, total: $1, selected: $2)) }
            .store(in: &observations)
        search.$focusRequest.sink { [weak self] _ in
            self?.takeFocusIfAsked()
        }.store(in: &observations)
        isSwitching = false
    }

    private static func status(showsNoResults: Bool, total: Int?, selected: Int?) -> String {
        if showsNoResults { return String(localized: "No Results") }
        guard let total, total > 0 else { return "" }
        return selected.map { "\($0 + 1)/\(total)" } ?? "\(total)"
    }

    /// `isPresented` itself changes only after this has heard of it.
    private var isShown = false

    private func setShown(_ shows: Bool, animated: Bool) {
        isShown = shows
        fade(shown: self.isShown, animated: animated, with: .snappy)
    }

    private func takeFocusIfAsked() {
        // Asked for before the dock is in a window, it waits for that.
        guard window != nil, let search, search.takeFieldFocusRequest() else { return }
        query.field.focus()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        takeFocusIfAsked()
    }

    private func perform(_ command: Selector) -> Bool {
        switch command {
        case #selector(insertNewline):
            search?.navigate(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? .newer : .older)
        case #selector(cancelOperation):
            search?.dismiss()
        default:
            return false
        }
        return true
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let gap = DS.Padding.s, side = Self.height, step = Self.stepSize
        let stepsWidth = step * 2 + DS.Padding.xs * 2
        place(closeGlass, leading: 0, y: 0, width: side, height: side)
        place(stepsGlass, leading: bounds.width - stepsWidth, y: 0, width: stepsWidth, height: side)
        let start = side + gap
        place(queryGlass, leading: start, y: 0, width: bounds.width - stepsWidth - gap - start, height: side)
        steps.setFrameSize(NSSize(width: stepsWidth, height: side))
        steps.place(olderButton, leading: DS.Padding.xs, y: 0, width: step, height: side)
        steps.place(newerButton, leading: DS.Padding.xs + step, y: 0, width: step, height: side)
    }

    /// Between its parts the terminal shows, and takes the click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func resetCursorRects() {
        for glass in [closeGlass, queryGlass, stepsGlass] {
            addCursorRect(glass.frame, cursor: .arrow)
        }
    }
}

/// What is being looked for: earlier searches, the field, and how many places there are.
private final class FindQueryView: FlippedView {
    let field = QueryTextField(placeholder: String(localized: "Find (field)"))
    var onPickRecent: (String) -> Void = { _ in }
    var isEditing = false {
        didSet { updateClearButton() }
    }

    private static let clearSize: CGFloat = 15
    private let historyButton = PlainButton(label: String(localized: "Recent Searches"))
    private let magnifier = GlyphView("magnifyingglass", role: .label)
    private let arrow = GlyphView("chevron.down", role: .captionEmphasis, scale: .small, color: .secondaryLabelColor)
    private let clearButton = GlyphButton("xmark.circle.fill", role: .label, label: "")
    private let status = StyledLabel(.caption, color: .secondaryLabelColor)

    init() {
        super.init(frame: .zero)
        historyButton.addSubview(magnifier)
        historyButton.addSubview(arrow)
        historyButton.sendAction(on: .leftMouseDown)
        historyButton.onPress = { [weak self] in self?.showHistory() }
        clearButton.setAccessibilityElement(false)
        clearButton.onPress = { [weak self] in self?.clear() }
        for view in [historyButton, field, clearButton, status] {
            addSubview(view)
        }
        updateClearButton()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func updateClearButton() {
        clearButton.isHidden = !isEditing || field.stringValue.isEmpty
        needsLayout = true
    }

    func showStatus(_ text: String) {
        status.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: DS.font(.caption).pointSize, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        status.isHidden = text.isEmpty
        needsLayout = true
    }

    private func clear() {
        field.dropComposition()
        field.show("")
        field.onEdit("")
        updateClearButton()
    }

    /// Around the field the capsule still is the field.
    override func mouseDown(with _: NSEvent) {
        if field.currentEditor() == nil {
            field.focus()
        }
    }

    private func showHistory() {
        let queries = FindHistory.shared.queries
        let menu = NSMenu()
        menu.autoenablesItems = false
        if queries.isEmpty {
            let item = NSMenuItem(title: String(localized: "No Recent Searches"), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        } else {
            menu.addItem(.header(String(localized: "Recent Searches")))
            for query in queries {
                menu.addItem(ClosureMenuItem(query) { [weak self] in self?.onPickRecent(query) })
            }
            let clear = ClosureMenuItem(String(localized: "Clear Recent Searches")) { FindHistory.shared.removeAll() }
            clear.setSymbol("trash", isDestructive: true)
            menu.addItem(.separator())
            menu.addItem(clear)
        }
        // Over the dock: under it, the window ends.
        let top = NSPoint(x: isRightToLeft ? historyButton.bounds.maxX - menu.size.width : 0, y: -DS.Padding.s)
        let above = historyButton.isFlipped
            ? NSPoint(x: top.x, y: top.y - menu.size.height)
            : NSPoint(x: top.x, y: historyButton.bounds.maxY + DS.Padding.s + menu.size.height)
        menu.popUp(positioning: nil, at: above, in: historyButton)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        func center(_ view: NSView, _ leading: CGFloat, width: CGFloat, height size: CGFloat) {
            place(view, leading: leading, y: (height - size) / 2, width: width, height: size)
        }
        let symbol = magnifier.intrinsicContentSize, small = arrow.intrinsicContentSize
        let historyWidth = DS.Padding.m + symbol.width + 2 + small.width + DS.Padding.s
        place(historyButton, leading: 0, y: 0, width: historyWidth, height: height)
        historyButton.place(magnifier, leading: DS.Padding.m, y: 0, width: symbol.width, height: height)
        historyButton.place(
            arrow,
            leading: DS.Padding.m + symbol.width + 2,
            y: 0,
            width: small.width,
            height: height,
        )
        var trailing = bounds.width - DS.Padding.s
        if !status.isHidden {
            let size = status.intrinsicContentSize
            trailing -= DS.Padding.xs + ceil(size.width)
            center(status, trailing, width: ceil(size.width), height: size.height)
            trailing -= DS.Padding.xs
        }
        if !clearButton.isHidden {
            trailing -= Self.clearSize
            center(clearButton, trailing, width: Self.clearSize, height: Self.clearSize)
            trailing -= DS.Padding.xs
        }
        center(field, historyWidth, width: trailing - historyWidth, height: field.intrinsicContentSize.height)
    }
}
