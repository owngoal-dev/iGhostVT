//
//  GhosttyConfigurationController.swift
//  iGhostVT
//

import Combine
import UIKit

/// The user's own configuration lines, and under them the configuration a new tab gets.
final class GhosttyConfigurationController: SettingsPageController {
    private let editor = ConfigurationEditorCell()
    private let file = ConfigurationFileCell()

    init() {
        super.init(title: String(localized: "Ghostty Configuration"))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Dragging the page is how the end of a long configuration is reached while typing.
        tableView.keyboardDismissMode = .interactive
        editor.onChange = { [weak self] text in
            UserDefaults.standard.set(text, forKey: GhosttyAppConfiguration.customConfigurationKey)
            self?.followCaret()
        }
        follow(AppTheme.shared)
        follow { [String(TerminalFontSize.base), GhosttyAppConfiguration.customConfiguration] }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            refresh()
        }
    }

    override func makeSections() -> [Section] {
        file.contents = GhosttyAppConfiguration
            .renderedConfig(for: traitCollection.userInterfaceStyle == .dark ? .dark : .light)
        return [
            Section(
                id: "custom",
                header: String(localized: "Custom Configuration"),
                footer: String(localized: "Only new tabs load the changed configuration."),
                cells: [editor]
            ),
            Section(id: "rendered", header: String(localized: "Configuration"), cells: [file]),
        ]
    }

    /// The editor grows with its text instead of scrolling, so the page keeps the caret in sight.
    private func followCaret() {
        UIView.performWithoutAnimation {
            tableView.performBatchUpdates(nil)
        }
        if let caret = editor.caretRect {
            tableView.scrollRectToVisible(tableView.convert(caret, from: editor), animated: false)
        }
    }
}

private final class ConfigurationEditorCell: UITableViewCell, UITextViewDelegate {
    var onChange: (String) -> Void = { _ in }

    private let textView = UITextView()
    private let placeholder = StyledLabel(.code, color: .placeholderText)
    private var isStraightening = false

    init() {
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none
        textView.text = GhosttyAppConfiguration
            .straighteningPunctuation(GhosttyAppConfiguration.customConfiguration)
        textView.font = DS.font(.code)
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false
        textView.autocapitalizationType = .none
        textView.autocorrectionType = .no
        textView.spellCheckingType = .no
        textView.smartDashesType = .no
        textView.smartQuotesType = .no
        textView.smartInsertDeleteType = .no
        if #available(iOS 17.0, *) {
            textView.inlinePredictionType = .no
        }
        textView.accessibilityLabel = String(localized: "Custom Configuration")
        textView.delegate = self

        // Config syntax, not copy: identical on every locale.
        placeholder.text = "cursor-style = bar\nfont-thicken = false"
        placeholder.numberOfLines = 0
        placeholder.isAccessibilityElement = false
        placeholder.isHidden = !textView.text.isEmpty

        for view in [textView, placeholder] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        let margins = contentView.layoutMarginsGuide
        let inset = textView.textContainerInset
        let bottom = textView.bottomAnchor.constraint(
            equalTo: contentView.bottomAnchor,
            constant: -SettingsCell.verticalMargin
        )
        bottom.priority = .required - 1
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: SettingsCell.verticalMargin),
            textView.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            bottom,
            placeholder.topAnchor.constraint(equalTo: textView.topAnchor, constant: inset.top),
            placeholder.leadingAnchor.constraint(
                equalTo: textView.leadingAnchor,
                constant: textView.textContainer.lineFragmentPadding
            ),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            textView.font = DS.font(.code)
        }
    }

    /// In the cell's coordinates.
    var caretRect: CGRect? {
        guard let caret = textView.selectedTextRange?.end else { return nil }
        let rect = textView.caretRect(for: caret)
        return rect.isNull || rect.isInfinite ? nil : convert(rect, from: textView)
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholder.isHidden = !textView.text.isEmpty
        // Half-typed text belongs to the input method until it is confirmed.
        guard !isStraightening, textView.markedTextRange == nil else { return }
        straightenPunctuation()
        onChange(textView.text)
    }

    /// The keyboard is told to leave quotes and dashes alone; pasted text and other input methods still bring them.
    /// Only those characters are replaced: the caret and undo stay as they were.
    private func straightenPunctuation() {
        let corrections = ConfigurationPunctuation.corrections(in: textView.text)
        guard !corrections.isEmpty, let selection = textView.selectedTextRange else { return }
        let afterCaret = textView.offset(from: selection.end, to: textView.endOfDocument)
        isStraightening = true
        for correction in corrections {
            guard let start = textView.position(
                from: textView.beginningOfDocument,
                offset: correction.range.location
            ),
                let end = textView.position(from: start, offset: correction.range.length),
                let range = textView.textRange(from: start, to: end)
            else { continue }
            textView.replace(range, withText: correction.replacement)
        }
        isStraightening = false
        if let caret = textView.position(from: textView.endOfDocument, offset: -afterCaret) {
            textView.selectedTextRange = textView.textRange(from: caret, to: caret)
        }
    }
}

/// `ghostty.conf` as a new tab gets it: a strip with the name, the number of lines and Copy, then the lines,
/// which scroll sideways.
private final class ConfigurationFileCell: UITableViewCell {
    var contents = "" {
        didSet {
            if contents != oldValue {
                showLines()
            }
        }
    }

    private let countLabel = StyledLabel(.caption, color: .secondaryLabel.faded(to: 0.7))
    private let numbers = UILabel()
    private let code = UITextView()
    private lazy var codeWidth = code.widthAnchor.constraint(equalToConstant: 0)

    init() {
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none
        let header = makeHeader()
        let lines = makeLines()
        for view in [header, lines] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        let bottom = lines.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        bottom.priority = .required - 1
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: contentView.topAnchor),
            header.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            lines.topAnchor.constraint(equalTo: header.bottomAnchor),
            lines.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            lines.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            bottom,
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func makeHeader() -> UIView {
        let icon = UIImageView(image: UIImage(systemName: "doc.text"))
        icon.tintColor = .secondaryLabel
        // Named for the button below: left out, it would be `.large` there and not here.
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1, scale: .medium)
            .applying(UIImage.SymbolConfiguration(weight: .semibold))
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let name = StyledLabel(.captionEmphasis, color: .secondaryLabel)
        name.text = "ghostty.conf"
        name.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        // The title stays "Copy" so the strip keeps its height; the indicator confirms.
        var configuration = UIButton.Configuration.plain()
        configuration.title = String(localized: "Copy")
        configuration.image = UIImage(systemName: "doc.on.doc")
        configuration.imagePadding = DS.Padding.xs
        configuration.contentInsets = .zero
        configuration.preferredSymbolConfigurationForImage = icon.preferredSymbolConfiguration
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = DS.font(.captionEmphasis)
            return attributes
        }
        let copy = TextSizedButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            copyToPasteboard(contents)
            CopiedIndicator.present(in: window)
        })
        copy.setContentHuggingPriority(.required, for: .horizontal)
        copy.setContentCompressionResistancePriority(.required, for: .horizontal)

        let strip = UIStackView(arrangedSubviews: [icon, name, countLabel, copy])
        strip.alignment = .center
        strip.spacing = DS.Padding.s
        strip.backgroundColor = .tertiarySystemFill
        strip.isLayoutMarginsRelativeArrangement = true
        strip.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: DS.Padding.s,
            leading: DS.Padding.m,
            bottom: DS.Padding.s,
            trailing: DS.Padding.m
        )
        return strip
    }

    private func makeLines() -> UIView {
        // Line numbers are noise for VoiceOver; the code lines carry the content.
        numbers.isAccessibilityElement = false
        numbers.numberOfLines = 0
        numbers.setContentCompressionResistancePriority(.required, for: .horizontal)
        code.isEditable = false
        code.isScrollEnabled = false
        code.backgroundColor = .clear
        code.textContainerInset = .zero
        code.textContainer.lineFragmentPadding = 0
        codeWidth.isActive = true

        // Not a stack view: it keeps texts that take several lines to an equal share of its width. Left and right, not
        // leading and trailing: the file reads the same way in every language.
        let scrollView = UIScrollView()
        scrollView.showsHorizontalScrollIndicator = false
        for view in [numbers, code] {
            view.translatesAutoresizingMaskIntoConstraints = false
            scrollView.addSubview(view)
        }
        let content = scrollView.contentLayoutGuide
        NSLayoutConstraint.activate([
            code.topAnchor.constraint(equalTo: content.topAnchor, constant: DS.Padding.m),
            code.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -DS.Padding.m),
            code.rightAnchor.constraint(equalTo: content.rightAnchor, constant: -DS.Padding.m),
            code.leftAnchor.constraint(equalTo: numbers.rightAnchor, constant: DS.Padding.m),
            numbers.topAnchor.constraint(equalTo: code.topAnchor),
            numbers.leftAnchor.constraint(equalTo: content.leftAnchor, constant: DS.Padding.m),
            scrollView.frameLayoutGuide.heightAnchor.constraint(equalTo: content.heightAnchor),
        ])
        return scrollView
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        // The attributed text holds fonts of one size.
        if state.traitCollection.preferredContentSizeCategory != shownCategory {
            showLines()
        }
    }

    private var shownCategory: UIContentSizeCategory?

    private func showLines() {
        shownCategory = traitCollection.preferredContentSizeCategory
        var lines = contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        countLabel.text = String.localizedStringWithFormat(
            NSLocalizedString("%lld lines", comment: "A line count"),
            lines.count
        )
        let font = DS.font(.code)
        // One fixed height for both columns: a line in another script's font would move the code off its numbers.
        let lineHeight = font.lineHeight.rounded(.up)
        func attributes(_ color: UIColor, _ alignment: NSTextAlignment) -> [NSAttributedString.Key: Any] {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            paragraph.alignment = alignment
            paragraph.baseWritingDirection = .leftToRight
            return [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        }
        numbers.attributedText = NSAttributedString(
            string: lines.indices.map { String($0 + 1) }.joined(separator: "\n"),
            attributes: attributes(.secondaryLabel.faded(to: 0.5), .right)
        )
        let text = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let line = index == lines.count - 1 ? line : line + "\n"
            if let separator = line.range(of: " = ") {
                text.append(NSAttributedString(
                    string: String(line[..<separator.lowerBound]),
                    attributes: attributes(.tintColor, .left)
                ))
                text.append(NSAttributedString(string: " = ", attributes: attributes(.secondaryLabel, .left)))
                text.append(NSAttributedString(
                    string: String(line[separator.upperBound...]),
                    attributes: attributes(.label, .left)
                ))
            } else {
                text.append(NSAttributedString(string: line, attributes: attributes(.secondaryLabel, .left)))
            }
        }
        code.attributedText = text
        codeWidth.constant = text.size().width.rounded(.up) + 1
    }
}
