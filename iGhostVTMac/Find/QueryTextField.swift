//
//  QueryTextField.swift
//  iGhostVT
//

import AppKit
import Combine

/// A bare field for something to look for: no border, no ring, and no help with spelling. While an input method is
/// composing, every key and every change is its own business.
final class QueryTextField: NSTextField, NSTextFieldDelegate {
    var onEdit: (String) -> Void = { _ in }
    /// The key's selector; true when it was dealt with.
    var onCommand: (Selector) -> Bool = { _ in false }
    var onFocusChange: (Bool) -> Void = { _ in }

    private var textSize: AnyCancellable?

    init(placeholder: String) {
        super.init(frame: .zero)
        placeholderString = placeholder
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        usesSingleLineMode = true
        lineBreakMode = .byClipping
        cell?.isScrollable = true
        alignToLeadingEdge()
        delegate = self
        setAccessibilityLabel(placeholder)
        font = DS.font(.body)
        textSize = DS.textSizeDidChange.sink { [weak self] in
            self?.font = DS.font(.body)
            self?.superview?.needsLayout = true
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var isComposing: Bool {
        (currentEditor() as? NSTextView)?.hasMarkedText() ?? false
    }

    /// Text from elsewhere. Written only when it differs, or the insertion point would jump.
    func show(_ text: String) {
        if !isComposing, stringValue != text {
            stringValue = text
        }
    }

    func focus() {
        guard let window else { return }
        window.makeFirstResponder(self)
        currentEditor()?.selectAll(nil)
    }

    /// Gives up the keyboard, to nobody.
    func endEditing() {
        if currentEditor() != nil {
            window?.makeFirstResponder(nil)
        }
    }

    func dropComposition() {
        guard isComposing, let editor = currentEditor() as? NSTextView else { return }
        editor.inputContext?.discardMarkedText()
        editor.unmarkText()
    }

    /// `controlTextDidBeginEditing` waits for the first change; clicking into the field already counts.
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if let editor = currentEditor() as? NSTextView {
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isContinuousSpellCheckingEnabled = false
            if #available(macOS 14.0, *) {
                editor.inlinePredictionType = .no
            }
        }
        onFocusChange(true)
        return true
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocusChange(false)
    }

    func controlTextDidChange(_: Notification) {
        if !isComposing {
            onEdit(stringValue)
        }
    }

    func control(_: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        !textView.hasMarkedText() && onCommand(selector)
    }
}
