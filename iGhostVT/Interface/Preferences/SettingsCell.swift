//
//  SettingsCell.swift
//  iGhostVT
//

import UIKit

/// One settings row: a title, an optional second line, and a value or a control at the trailing edge.
/// At accessibility text sizes the value goes under the title, where it has the whole width.
class SettingsCell: UITableViewCell {
    let titleLabel = StyledLabel(.body)
    let detailLabel = StyledLabel(.detail, color: .secondaryLabel)
    let valueLabel = StyledLabel(.body, color: .secondaryLabel)
    /// The title and the second line.
    let texts = UIStackView()

    var onSelect: (() -> Void)?
    /// Swiping the row or its context menu removes what it stands for.
    var onRemove: (() -> Void)?

    var isEnabled = true {
        didSet { updateTitleColor() }
    }

    /// The one in use among rows to choose from.
    var isChosen = false {
        didSet { accessoryType = isChosen ? .checkmark : .none }
    }

    /// Whether the value takes more lines when it does not fit beside the title, or the title does. The other one keeps
    /// to one line and its own width: left to itself, a stack view gives labels that wrap half the row each.
    var wrapsValue = false {
        didSet {
            valueLabel.setContentCompressionResistancePriority(
                wrapsValue ? .defaultHigh - 1 : .defaultHigh + 1,
                for: .horizontal
            )
            updateLines()
        }
    }

    fileprivate var titleColor = UIColor.label {
        didSet { updateTitleColor() }
    }

    private let row = UIStackView()
    private let control: UIView?
    private let movesControl: Bool
    private var isStacked: Bool?
    private lazy var valueMargin = row.heightAnchor.constraint(
        greaterThanOrEqualTo: valueLabel.heightAnchor,
        constant: 2 * Self.verticalMargin
    )

    /// The system's own row: 44 points, 52 since iOS 26.
    static let verticalMargin: CGFloat = if #available(iOS 26.0, *) {
        15
    } else {
        11
    }

    private static let minimumHeight: CGFloat = if #available(iOS 26.0, *) {
        52
    } else {
        44
    }

    convenience init(_ title: String.LocalizationValue, onSelect: (() -> Void)? = nil) {
        self.init(verbatim: String(localized: title), onSelect: onSelect)
    }

    convenience init(verbatim title: String, onSelect: (() -> Void)? = nil) {
        self.init(title: title, control: nil)
        self.onSelect = onSelect
    }

    /// `movesControl`: a control as wide as its text goes under the title together with the value.
    fileprivate init(title: String?, control: UIView?, movesControl: Bool = false) {
        self.control = control
        self.movesControl = movesControl
        super.init(style: .default, reuseIdentifier: nil)
        isAccessibilityElement = true
        titleLabel.text = title
        detailLabel.numberOfLines = 0
        detailLabel.isHidden = true
        valueLabel.isHidden = true
        valueLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)

        texts.axis = .vertical
        texts.spacing = 2
        texts.isLayoutMarginsRelativeArrangement = true
        texts.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: Self.verticalMargin,
            leading: 0,
            bottom: Self.verticalMargin,
            trailing: 0
        )
        texts.addArrangedSubview(titleLabel)
        texts.addArrangedSubview(detailLabel)
        texts.isHidden = title == nil

        row.alignment = .center
        row.spacing = DS.Padding.m
        row.addArrangedSubview(texts)
        contentView.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        let margins = contentView.layoutMarginsGuide
        // Below required: the table holds the row at its estimated height until it has been measured.
        let bottom = row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottom.priority = .required - 1
        let height = row.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumHeight)
        height.priority = .required - 1
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor),
            row.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            bottom,
            height,
        ])
        stack(UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var detail: String? {
        get { detailLabel.text }
        set {
            detailLabel.text = newValue
            detailLabel.isHidden = newValue == nil
        }
    }

    var value: String? {
        get { valueLabel.text }
        set {
            valueLabel.text = newValue
            valueLabel.isHidden = newValue == nil
            updateLines()
        }
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        stack(state.traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
    }

    private func stack(_ isStacked: Bool) {
        guard isStacked != self.isStacked else { return }
        self.isStacked = isStacked
        updateLines()
        if isStacked {
            texts.addArrangedSubview(valueLabel)
        } else {
            // `texts` is inside `row`, and a stack view leaves a view that is anywhere inside it where it is.
            valueLabel.removeFromSuperview()
            row.insertArrangedSubview(valueLabel, at: 1)
            row.setCustomSpacing(control == nil ? UIStackView.spacingUseDefault : DS.Padding.s, after: valueLabel)
        }
        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        // Under the title, or without one, text starts where the title would.
        let alignment: NSTextAlignment = isStacked || texts.isHidden ? .natural : isRightToLeft ? .left : .right
        valueLabel.textAlignment = alignment
        (control as? UITextField)?.textAlignment = alignment
        // Moving a view drops its constraints.
        valueMargin.isActive = !isStacked
        if let control {
            if isStacked, movesControl, !texts.isHidden {
                texts.addArrangedSubview(control)
            } else if control.superview !== row {
                control.removeFromSuperview()
                row.addArrangedSubview(control)
            }
        }
    }

    private func updateLines() {
        let isBeside = value != nil && isStacked == false
        let keepsTitle = isBeside && wrapsValue
        titleLabel.numberOfLines = keepsTitle ? 1 : 0
        titleLabel.setContentHuggingPriority(keepsTitle ? .required - 1 : .defaultLow, for: .horizontal)
        valueLabel.numberOfLines = isBeside && !wrapsValue ? 1 : 0
    }

    private func updateTitleColor() {
        titleLabel.textColor = isEnabled ? titleColor : .tertiaryLabel
    }

    // MARK: - VoiceOver reads the row as one element

    override var accessibilityLabel: String? {
        get {
            [titleLabel.text, detailLabel.text].compactMap(\.self).joined(separator: ", ")
        }
        set {}
    }

    override var accessibilityValue: String? {
        get { valueLabel.text }
        set {}
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get {
            guard onSelect != nil else { return .staticText }
            guard isEnabled else { return [.button, .notEnabled] }
            return isChosen ? [.button, .selected] : .button
        }
        set {}
    }
}

/// A row that is itself the button.
final class SettingsButtonCell: SettingsCell {
    convenience init(
        _ title: String.LocalizationValue,
        isDestructive: Bool = false,
        onSelect: @escaping () -> Void
    ) {
        self.init(title: String(localized: title), control: nil)
        titleColor = isDestructive ? .systemRed : .tintColor
        self.onSelect = onSelect
    }
}

final class SettingsSwitchCell: SettingsCell {
    private let toggle: UISwitch
    private let onChange: (Bool) -> Void

    convenience init(_ title: String.LocalizationValue, onChange: @escaping (Bool) -> Void) {
        self.init(verbatim: String(localized: title), onChange: onChange)
    }

    init(verbatim title: String, onChange: @escaping (Bool) -> Void) {
        let toggle = UISwitch()
        self.toggle = toggle
        self.onChange = onChange
        super.init(title: title, control: toggle)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        toggle.addAction(UIAction { [weak toggle] _ in
            guard let toggle else { return }
            onChange(toggle.isOn)
        }, for: .valueChanged)
    }

    var isOn: Bool {
        get { toggle.isOn }
        set {
            if toggle.isOn != newValue {
                toggle.setOn(newValue, animated: window != nil)
            }
        }
    }

    override var isEnabled: Bool {
        didSet { toggle.isEnabled = isEnabled }
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        toggle.onTintColor = tintColor
    }

    override var accessibilityLabel: String? {
        get { [titleLabel.text, valueLabel.text].compactMap(\.self).joined(separator: ", ") }
        set {}
    }

    override var accessibilityValue: String? {
        get { toggle.accessibilityValue }
        set {}
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get { toggle.accessibilityTraits }
        set {}
    }

    override var accessibilityActivationPoint: CGPoint {
        get { toggle.accessibilityActivationPoint }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        toggle.setOn(!toggle.isOn, animated: true)
        onChange(toggle.isOn)
        return true
    }
}

/// The current choice in the accent color; pressing it opens the menu.
final class SettingsMenuCell: SettingsCell {
    private let button: UIButton

    /// `label`: what VoiceOver calls the button, where the title alone says too little.
    init(_ title: String.LocalizationValue, label: String.LocalizationValue? = nil) {
        let button = TextSizedButton(configuration: .plain())
        self.button = button
        super.init(title: String(localized: title), control: button, movesControl: true)
        isAccessibilityElement = false
        titleLabel.isAccessibilityElement = false
        button.accessibilityLabel = String(localized: label ?? title)
        button.showsMenuAsPrimaryAction = true
        button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultHigh - 1, for: .horizontal)
        button.configuration?.contentInsets = NSDirectionalEdgeInsets(
            top: Self.verticalMargin,
            leading: 0,
            bottom: Self.verticalMargin,
            trailing: 0
        )
        button.configuration?.image = UIImage(systemName: "chevron.up.chevron.down")
        button.configuration?.imagePlacement = .trailing
        button.configuration?.imagePadding = DS.Padding.xs
        button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            textStyle: .body,
            scale: .small
        )
        button.configuration?.titleLineBreakMode = .byTruncatingMiddle
        button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .body)
            return attributes
        }
    }

    func show(_ choice: String, menu: UIMenu) {
        button.configuration?.title = choice
        button.accessibilityValue = choice
        button.menu = menu
    }
}

final class SettingsStepperCell: SettingsCell {
    private let stepper: UIStepper

    init(_ title: String.LocalizationValue, range: ClosedRange<Int>, onChange: @escaping (Int) -> Void) {
        let stepper = UIStepper()
        self.stepper = stepper
        super.init(title: String(localized: title), control: stepper)
        isAccessibilityElement = false
        valueLabel.isAccessibilityElement = false
        stepper.accessibilityLabel = String(localized: title)
        stepper.minimumValue = Double(range.lowerBound)
        stepper.maximumValue = Double(range.upperBound)
        stepper.setContentHuggingPriority(.required, for: .horizontal)
        stepper.setContentCompressionResistancePriority(.required, for: .horizontal)
        stepper.addAction(UIAction { [weak stepper] _ in
            guard let stepper else { return }
            onChange(Int(stepper.value))
        }, for: .valueChanged)
    }

    func show(_ number: Int, as text: String) {
        stepper.value = Double(number)
        value = text
        titleLabel.accessibilityValue = text
        stepper.accessibilityValue = text
    }
}

/// A text field, filling the row when there is no title before it.
final class SettingsFieldCell: SettingsCell, UITextFieldDelegate {
    let field: UITextField
    var onBegin: () -> Void = {}
    /// Return pressed, or the keyboard gone.
    var onCommit: () -> Void = {}

    /// `label`: what VoiceOver calls the field.
    init(_ title: String.LocalizationValue? = nil, label: String.LocalizationValue) {
        let field = UITextField()
        self.field = field
        super.init(title: title.map { String(localized: $0) }, control: field, movesControl: true)
        isAccessibilityElement = false
        titleLabel.isAccessibilityElement = false
        selectionStyle = .none
        onSelect = { [weak field] in field?.becomeFirstResponder() }
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        field.accessibilityLabel = String(localized: label)
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocorrectionType = .no
        field.returnKeyType = .done
        field.delegate = self
        field.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }

    func textFieldDidBeginEditing(_: UITextField) {
        onBegin()
    }

    func textFieldDidEndEditing(_: UITextField) {
        onCommit()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}
