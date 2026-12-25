//
//  KeyBarCells.swift
//  iGhostVT
//

import UIKit

#if !targetEnvironment(macCatalyst)

    /// A row of the accessory key pages: views side by side, as tall as the system's own rows.
    class KeyBarCell: UITableViewCell {
        private static let minimumHeight: CGFloat = if #available(iOS 26.0, *) { 52 } else { 44 }

        let row = UIStackView()

        override init(style: CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            isAccessibilityElement = false
            row.alignment = .center
            row.spacing = DS.Padding.m
            row.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(row)
            let margins = contentView.layoutMarginsGuide
            let minimumHeight = row.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumHeight)
            // The table first lays a row out at an estimate.
            minimumHeight.priority = .required - 1
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: contentView.topAnchor),
                row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                row.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
                minimumHeight,
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }

    /// One key: a button that takes it off the bar or puts it on, its glyph and its name.
    final class KeyBarKeyCell: KeyBarCell {
        enum Change {
            case add
            case remove
        }

        private let changeButton = TextSizedButton(type: .custom)
        private let glyph = KeyGlyphView(.row)
        private let names = KeyBarNames()
        private let note = StyledLabel(.detail, color: .secondaryLabel)
        private let chevron = UIImageView(image: UIImage(systemName: "chevron.forward"))
        private var onChange: (() -> Void)?

        override init(style: CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            changeButton.configuration = .plain()
            changeButton.configuration?.contentInsets = NSDirectionalEdgeInsets(
                top: DS.Padding.m,
                leading: 0,
                bottom: DS.Padding.m,
                trailing: 0,
            )
            changeButton.configurationUpdateHandler = { button in
                button.configuration?.preferredSymbolConfigurationForImage = DS.symbolConfiguration(.symbol)
            }
            changeButton.addAction(UIAction { [weak self] _ in self?.onChange?() }, for: .primaryActionTriggered)
            chevron.tintColor = .secondaryLabel
            chevron.preferredSymbolConfiguration = .init(textStyle: .footnote)
            for view in [changeButton, note, chevron] {
                view.setContentHuggingPriority(.required, for: .horizontal)
                view.setContentCompressionResistancePriority(.required, for: .horizontal)
            }
            for view in [changeButton, glyph, names, note, chevron] {
                row.addArrangedSubview(view)
            }
            names.onLayout = { [weak self] in self?.setNeedsLayout() }
        }

        /// `onSelect`: what a tap on the row does, if anything. Nil `key` is the row that makes a custom one.
        func show(
            _ key: KeyboardBarKey?,
            _ change: Change,
            note noteText: String? = nil,
            onChange: (() -> Void)?,
            onSelect: (() -> Void)?,
        ) {
            let name = key?.displayName ?? String(localized: "Add Custom Key…")
            self.onChange = onChange
            changeButton.configuration?.image = UIImage(
                systemName: change == .add ? "plus.circle.fill" : "minus.circle.fill",
            )
            changeButton.configuration?.baseForegroundColor = change == .add ? .systemGreen : .systemRed
            changeButton.isUserInteractionEnabled = onChange != nil
            changeButton.isAccessibilityElement = onChange != nil
            changeButton.accessibilityLabel = change == .add
                ? String(localized: "Add \(name)")
                : String(localized: "Remove \(name)")
            glyph.isHidden = key == nil
            if let key {
                glyph.show(key)
            }
            let isDrawnAsSomethingElse = change == .remove && key?.look != nil
            names.show(name, detail: isDrawnAsSomethingElse ? key?.sentText.map(Self.sends) : nil)
            names.onSelect = onSelect
            names.accessibilityHint = key != nil && onSelect != nil ? String(localized: "Edit Key") : nil
            note.text = noteText
            note.isHidden = noteText == nil
            chevron.isHidden = key == nil || onSelect == nil
        }

        /// The line under the row starts where the name does, which the text size decides. The table counts from where
        /// it would start the line itself, which is where the row does.
        override func layoutSubviews() {
            super.layoutSubviews()
            let isMirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
            let start = isMirrored ? row.bounds.maxX - names.frame.maxX : names.frame.minX
            let inset = UIEdgeInsets(top: 0, left: start, bottom: 0, right: 0)
            if separatorInset != inset {
                separatorInset = inset
            }
        }

        private static func sends(_ text: String) -> String {
            String(
                format: NSLocalizedString("Sends “%@”", comment: "What a custom accessory key types"),
                text,
            )
        }
    }

    /// A key's name, spoken together with what it sends; a button where a tap edits the key.
    private final class KeyBarNames: UIStackView {
        var onSelect: (() -> Void)? {
            didSet { accessibilityTraits = onSelect == nil ? .staticText : .button }
        }

        /// The row is laid out before the stack view in it has put the names in place.
        var onLayout: (() -> Void)?

        private let name = StyledLabel(.body)
        private let detail = StyledLabel(.detail, color: .secondaryLabel)

        init() {
            super.init(frame: .zero)
            axis = .vertical
            spacing = 2
            isAccessibilityElement = true
            isLayoutMarginsRelativeArrangement = true
            directionalLayoutMargins = NSDirectionalEdgeInsets(
                top: DS.Padding.s,
                leading: 0,
                bottom: DS.Padding.s,
                trailing: 0,
            )
            name.numberOfLines = 0
            addArrangedSubview(name)
            addArrangedSubview(detail)
        }

        @available(*, unavailable)
        required init(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func show(_ name: String, detail: String?) {
            self.name.text = name
            self.detail.text = detail
            self.detail.isHidden = detail == nil
            accessibilityLabel = [name, detail].compactMap(\.self).joined(separator: ", ")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
        }

        override func accessibilityActivate() -> Bool {
            onSelect?()
            return onSelect != nil
        }
    }

    /// The bar as it is arranged, scrolling sideways once it is wider than the row.
    final class KeyBarPreviewCell: KeyBarCell {
        private let keys = UIStackView()

        override init(style: CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            keys.spacing = DS.Padding.s
            keys.alignment = .center
            let scrollView = KeyBarPreviewScrollView()
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.fill(with: keys, insets: NSDirectionalEdgeInsets(
                top: 0,
                leading: DS.Padding.xs,
                bottom: 0,
                trailing: DS.Padding.xs,
            ))
            row.alignment = .fill
            row.addArrangedSubview(scrollView)
            NSLayoutConstraint.activate([
                keys.heightAnchor.constraint(equalTo: scrollView.heightAnchor),
                scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 74),
            ])
        }

        func show(_ entries: [KeyboardBarStore.Entry]) {
            for view in keys.arrangedSubviews {
                view.removeFromSuperview()
            }
            for entry in entries {
                let glyph = KeyGlyphView(.preview)
                glyph.show(entry.key)
                keys.addArrangedSubview(glyph)
            }
        }
    }

    /// Starts at the first key, which is at its right end in a right-to-left language, and stays by the keys it shows
    /// when the bar gets longer or shorter.
    private final class KeyBarPreviewScrollView: UIScrollView {
        private var reach: CGFloat = 0

        override func layoutSubviews() {
            super.layoutSubviews()
            let reach = max(0, contentSize.width - bounds.width)
            guard reach != self.reach else { return }
            let change = reach - self.reach
            self.reach = reach
            if effectiveUserInterfaceLayoutDirection == .rightToLeft {
                contentOffset.x = max(0, contentOffset.x + change)
            }
        }
    }

    /// A row that is a red button.
    final class KeyBarDestructiveCell: KeyBarCell {
        private let label = StyledLabel(.body, color: .systemRed)

        override init(style: CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            isAccessibilityElement = true
            row.addArrangedSubview(label)
        }

        func show(_ title: String, isEnabled: Bool) {
            label.text = title
            label.textColor = isEnabled ? .systemRed : .tertiaryLabel
            accessibilityLabel = title
            accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
        }
    }

    final class KeyBarSwitchCell: KeyBarCell {
        private let label = StyledLabel(.body)
        private let toggle = UISwitch()
        private var onChange: ((Bool) -> Void)?

        override init(style: CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            selectionStyle = .none
            label.numberOfLines = 0
            label.isAccessibilityElement = false
            toggle.setContentHuggingPriority(.required, for: .horizontal)
            toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
            toggle.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                onChange?(toggle.isOn)
            }, for: .valueChanged)
            row.addArrangedSubview(label)
            row.addArrangedSubview(toggle)
        }

        func show(_ title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) {
            label.text = title
            toggle.accessibilityLabel = title
            toggle.setOn(isOn, animated: window != nil)
            self.onChange = onChange
        }
    }

    /// The text over or under a section, in the settings pages' own sizes or, as in a form, the system's.
    final class KeyBarCaptionView: UITableViewHeaderFooterView {
        init(_ text: String, isHeader: Bool, hasSystemSize: Bool = false) {
            super.init(reuseIdentifier: nil)
            configurationUpdateHandler = { view, state in
                var content: UIListContentConfiguration = isHeader ? .groupedHeader() : .groupedFooter()
                content = content.updated(for: state)
                content.text = text
                if !hasSystemSize {
                    content.textProperties.font = DS.font(isHeader ? .caption : .detail)
                    content.textProperties.transform = .none
                } else if #available(iOS 26.0, *) {
                    // The system's own is bold.
                    content.textProperties.font = DS.font(.body)
                }
                view.contentConfiguration = content
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }

#endif
