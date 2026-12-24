//
//  FindTextField.swift
//  iGhostVT
//

import UIKit

/// The search field of `FindDockView`. Leaves text still being composed alone: nothing is searched or replaced, and
/// Return and Escape belong to the input method.
final class FindTextField: UITextField, UITextFieldDelegate {
    var search: TerminalSearch? {
        didSet {
            guard search !== oldValue else { return }
            oldValue?.isEditing = false
            dropComposition()
        }
    }

    private var wantsFocus = false

    init() {
        super.init(frame: .zero)
        borderStyle = .none
        autocapitalizationType = .none
        autocorrectionType = .no
        spellCheckingType = .no
        smartDashesType = .no
        smartQuotesType = .no
        smartInsertDeleteType = .no
        if #available(iOS 17.0, *) {
            inlinePredictionType = .no
        }
        returnKeyType = .search
        enablesReturnKeyAutomatically = true
        clearButtonMode = .whileEditing
        focusEffect = nil
        font = DS.font(.body)
        placeholder = String(localized: "Find (field)")
        accessibilityLabel = String(localized: "Find (field)")
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        delegate = self
        addTarget(self, action: #selector(changed), for: .editingChanged)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Text that did not come from this field: a selection searched for, a recent search.
    func show(_ query: String) {
        guard markedTextRange == nil, text != query else { return }
        text = query
    }

    /// Text still being composed goes with the search it was meant for: left in the field, it would be there for the
    /// next one, and committed later it would be searched for in another tab or after Find has closed.
    func dropComposition() {
        guard markedTextRange != nil else { return }
        text = search?.query
    }

    /// An alert gives the keyboard back to the field it took it from, hidden or not: the tab may have closed meanwhile,
    /// and the next one may not be searching.
    override var canBecomeFirstResponder: Bool {
        search?.isPresented == true && super.canBecomeFirstResponder
    }

    /// Takes the keyboard and selects the text.
    func takeFocus() {
        wantsFocus = true
        settleFocus()
    }

    /// Lets the terminal take the keyboard over; it comes down only if nothing has.
    func releaseFocus() {
        wantsFocus = false
        settleFocus()
    }

    /// A turn later, when a tab switch or a menu has finished with the focus. The last call wins.
    private func settleFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard wantsFocus else {
                if isFirstResponder {
                    resignFirstResponder()
                }
                return
            }
            guard window != nil, becomeFirstResponder() else { return }
            // It may have stayed the first responder through a change of search.
            search?.isEditing = true
            selectedTextRange = textRange(from: beginningOfDocument, to: endOfDocument)
        }
    }

    @objc private func changed() {
        guard markedTextRange == nil else { return }
        search?.edit(text ?? "")
    }

    func textFieldDidBeginEditing(_: UITextField) {
        search?.isEditing = true
    }

    func textFieldDidEndEditing(_: UITextField) {
        search?.isEditing = false
    }

    func textFieldShouldReturn(_: UITextField) -> Bool {
        search?.navigate(.older)
        return false
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            font = DS.font(.body)
        }
    }

    // MARK: - Keys

    override var keyCommands: [UIKeyCommand]? {
        guard markedTextRange == nil else { return [] }
        return [
            command("\r", .shift, #selector(findNewer)),
            command(UIKeyCommand.inputEscape, [], #selector(close)),
        ]
    }

    private func command(_ input: String, _ modifiers: UIKeyModifierFlags, _ action: Selector) -> UIKeyCommand {
        let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
        command.wantsPriorityOverSystemBehavior = true
        return command
    }

    @objc private func findNewer() {
        search?.navigate(.newer)
    }

    @objc private func close() {
        search?.dismiss()
    }
}
