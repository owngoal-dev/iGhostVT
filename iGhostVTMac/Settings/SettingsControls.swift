//
//  SettingsControls.swift
//  iGhostVT
//

import AppKit
import Combine

private extension NSControl {
    /// A bezel has a few fixed heights and does not grow with its text.
    func setFont(_ font: NSFont) {
        if #available(macOS 26, *), font.pointSize > 20 {
            controlSize = .extraLarge
        } else {
            controlSize = font.pointSize > 15 ? .large : .regular
        }
        self.font = font
    }
}

/// A push button, a checkbox or a bare symbol that runs a closure, at the text size chosen in Settings.
final class SettingsButton: NSButton {
    private let role: DS.TextRole
    private let handler: (SettingsButton) -> Void
    private var textSize: AnyCancellable?

    private init(_ role: DS.TextRole, _ handler: @escaping (SettingsButton) -> Void) {
        self.role = role
        self.handler = handler
        super.init(frame: .zero)
        target = self
        action = #selector(press)
        textSize = DS.textSizeDidChange.sink { [weak self] in self?.scale() }
        scale()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func push(_ title: String.LocalizationValue, _ handler: @escaping () -> Void) -> SettingsButton {
        let button = SettingsButton(.body) { _ in handler() }
        button.bezelStyle = .rounded
        button.title = String(localized: title)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    static func checkbox(
        _ title: String.LocalizationValue,
        _ handler: @escaping (Bool) -> Void,
    ) -> SettingsButton {
        checkbox(verbatim: String(localized: title), handler)
    }

    static func checkbox(verbatim title: String, _ handler: @escaping (Bool) -> Void) -> SettingsButton {
        let button = SettingsButton(.body) { handler($0.isOn) }
        button.setButtonType(.switch)
        button.title = title
        button.lineBreakMode = .byTruncatingTail
        return button
    }

    /// `size`: the click target, whatever the symbol's own size.
    static func icon(
        _ symbol: String,
        _ label: String.LocalizationValue,
        role: DS.TextRole = .body,
        size: NSSize? = nil,
        _ handler: @escaping () -> Void,
    ) -> SettingsButton {
        let button = SettingsButton(role) { _ in handler() }
        button.title = ""
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.setAccessibilityLabel(String(localized: label))
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        if let size {
            button.widthAnchor.constraint(equalToConstant: size.width).isActive = true
            button.heightAnchor.constraint(equalToConstant: size.height).isActive = true
        }
        return button
    }

    /// Text alone.
    static func link(_ title: String.LocalizationValue, _ handler: @escaping () -> Void) -> SettingsButton {
        let button = SettingsButton(.labelEmphasis) { _ in handler() }
        button.title = String(localized: title)
        button.isBordered = false
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    func setLinkColor(_ color: NSColor) {
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: DS.font(role), .foregroundColor: color,
        ])
    }

    /// The button in line with a value that opens what is behind it.
    static func arrow(_ label: String.LocalizationValue, _ handler: @escaping () -> Void) -> SettingsButton {
        icon("arrow.up.right.circle.fill", label, handler)
    }

    var isOn: Bool {
        get { state == .on }
        set { state = newValue ? .on : .off }
    }

    private func scale() {
        setFont(DS.font(role))
        symbolConfiguration = DS.symbolConfiguration(role)
    }

    @objc private func press() {
        handler(self)
    }
}

/// A pop-up button of a fixed width; a long value loses its middle. It builds its menu as that opens.
final class SettingsPopUpButton: NSPopUpButton, NSMenuDelegate {
    /// What the button reads, which need not be the title of the ticked item.
    var value = "" {
        didSet {
            (cell as? NSPopUpButtonCell)?.menuItem = NSMenuItem(title: value, action: nil, keyEquivalent: "")
            setAccessibilityValue(value)
            needsDisplay = true
        }
    }

    private let makeItems: () -> [NSMenuItem]
    private var textSize: AnyCancellable?

    init(width: CGFloat, label: String, items: @escaping () -> [NSMenuItem]) {
        makeItems = items
        super.init(frame: .zero, pullsDown: false)
        autoenablesItems = false
        let cell = cell as? NSPopUpButtonCell
        cell?.usesItemFromMenu = false
        cell?.altersStateOfSelectedItem = false
        cell?.lineBreakMode = .byTruncatingMiddle
        // One item, or the button has nothing to open.
        menu?.addItem(NSMenuItem())
        menu?.delegate = self
        setAccessibilityLabel(label)
        widthAnchor.constraint(equalToConstant: width).isActive = true
        textSize = DS.textSizeDidChange.sink { [weak self] in self?.setFont(DS.font(.body)) }
        setFont(DS.font(.body))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The ticked item opens over the button.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = makeItems()
        select(menu.items.first { $0.state == .on })
    }
}

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, isOn: Bool = false, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
        state = isOn ? .on : .off
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func choose() {
        handler()
    }
}

/// A text field that keeps what is typed as it is typed.
final class LiteralTextField: NSTextField, NSTextFieldDelegate {
    var onChange: (String) -> Void = { _ in }
    /// Return.
    var onSubmit: () -> Void = {}
    var onEndEditing: () -> Void = {}
    private var textSize: AnyCancellable?

    init(placeholder: String, width: CGFloat) {
        super.init(frame: .zero)
        placeholderString = placeholder
        bezelStyle = .roundedBezel
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        delegate = self
        widthAnchor.constraint(equalToConstant: width).isActive = true
        textSize = DS.textSizeDidChange.sink { [weak self] in self?.font = DS.font(.body) }
        font = DS.font(.body)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        (currentEditor() as? NSTextView)?.typesLiterally()
        return took
    }

    func controlTextDidChange(_: Notification) {
        onChange(stringValue)
    }

    func controlTextDidEndEditing(_: Notification) {
        onEndEditing()
    }

    func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            onSubmit()
        }
        return false
    }
}

/// After a resize a text view scrolls its first visible line to the top, and the margin above the first line of all out
/// of sight. This one stays at the top once there.
class SettingsTextView: NSTextView {
    override func setFrameSize(_ size: NSSize) {
        stayingAtTop { super.setFrameSize(size) }
    }

    /// The window growing for another pane ends as one.
    override func viewDidEndLiveResize() {
        stayingAtTop { super.viewDidEndLiveResize() }
    }

    private func stayingAtTop(_ resize: () -> Void) {
        let isAtTop = !visibleRect.isEmpty && visibleRect.minY <= 0
        resize()
        if isAtTop {
            scroll(.zero)
        }
    }
}

extension NSTextView {
    /// No smart quotes, dashes, corrections or suggestions: `--` stays two dashes.
    func typesLiterally() {
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        smartInsertDeleteEnabled = false
        if #available(macOS 14.0, *) {
            inlinePredictionType = .no
        }
    }
}

/// The dim explanation under a row's controls.
final class SettingsNote: WrappingLabel {
    convenience init(_ text: String.LocalizationValue) {
        self.init(verbatim: String(localized: text))
    }

    init(verbatim text: String) {
        super.init(.detail, color: .secondaryLabelColor)
        stringValue = text
    }
}
