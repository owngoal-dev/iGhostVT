//
//  ConfigurationPane.swift
//  iGhostVT
//

import AppKit
import Combine

/// The user's own Ghostty lines, and the whole configuration a new tab gets.
final class ConfigurationPane: NSViewController {
    private let rendered = RenderedConfigurationView()

    override func loadView() {
        let title = StyledLabel(.labelEmphasis)
        title.stringValue = String(localized: "Custom Configuration")
        title.alignment = .natural
        let editor = SettingsTableFrame(CustomConfigurationEditor())
        editor.heightAnchor.constraint(equalToConstant: 85).isActive = true
        let file = SettingsTableFrame(rendered)
        file.setContentHuggingPriority(.init(1), for: .vertical)
        let rows = [title, editor, SettingsNote("Only new tabs load the changed configuration."), file]
        let page = NSStackView(views: rows)
        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = DS.Padding.m
        let margin = SettingsForm.margin
        page.edgeInsets = NSEdgeInsets(top: margin, left: margin, bottom: margin, right: margin)
        for row in rows {
            row.widthAnchor.constraint(equalToConstant: SettingsForm.width).isActive = true
        }
        view = page
    }
}

private final class CustomConfigurationEditor: NSScrollView, NSTextViewDelegate {
    private let editor = PlaceholderTextView()
    private var textSize: AnyCancellable?

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        documentView = editor
        editor.autoresizingMask = .width
        editor.isVerticallyResizable = true
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: DS.Padding.xs, height: DS.Padding.s + DS.Padding.xs)
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.typesLiterally()
        // The file reads from the left in every language.
        editor.alignment = .left
        editor.baseWritingDirection = .leftToRight
        editor.textColor = .labelColor
        // Config syntax, not copy: identical on every locale.
        editor.placeholder = "cursor-style = bar\nfont-thicken = false"
        editor.setAccessibilityLabel(String(localized: "Custom Configuration"))
        editor.string = GhosttyAppConfiguration.customConfiguration
        editor.delegate = self
        textSize = DS.textSizeDidChange.sink { [editor] in editor.font = DS.font(.code) }
        editor.font = DS.font(.code)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Quotes and dashes that came in curled, by a paste say, are straightened where they stand.
    func textDidChange(_: Notification) {
        // Mid-composition the text is the input method's.
        guard !editor.hasMarkedText() else { return }
        let text = editor.string
        let straight = GhosttyAppConfiguration.straighteningPunctuation(text)
        if straight != text {
            let caret = editor.selectedRange().location
            let before = GhosttyAppConfiguration.straighteningPunctuation((text as NSString).substring(to: caret))
            // Comes back here with nothing left to straighten.
            editor.insertText(straight, replacementRange: NSRange(location: 0, length: (text as NSString).length))
            editor.setSelectedRange(NSRange(location: (before as NSString).length, length: 0))
            return
        }
        UserDefaults.standard.set(text, forKey: GhosttyAppConfiguration.customConfigurationKey)
    }
}

private final class PlaceholderTextView: SettingsTextView {
    var placeholder = ""

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let font else { return }
        let origin = textContainerOrigin
        (placeholder as NSString).draw(
            at: NSPoint(x: origin.x + (textContainer?.lineFragmentPadding ?? 0), y: origin.y),
            withAttributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor],
        )
    }
}

/// What a new tab is configured with, under a header that stays put.
private final class RenderedConfigurationView: NSView {
    private let countLabel = StyledLabel(.caption, color: .tertiaryLabelColor)
    private let numbers = CodeTextView()
    private let code = CodeTextView()
    private let page = NSView()
    private var contents = ""
    private var changes: Set<AnyCancellable> = []

    init() {
        super.init(frame: .zero)
        let header = makeHeader()
        numbers.isSelectable = false
        numbers.setAccessibilityElement(false)
        // The numbers are noise for VoiceOver; the code carries the content.
        numbers.setAccessibilityHidden(true)
        code.isSelectable = true
        page.addSubview(numbers)
        page.addSubview(code)
        let scroll = TopAlignedScrollView(page)
        scroll.hasHorizontalScroller = false
        for view in [header, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        AppTheme.shared.didChange.sink { [weak self] in self?.update() }.store(in: &changes)
        UserDefaults.observeChanges({ TerminalFontSize.base }) { [weak self] _ in self?.update() }.store(in: &changes)
        UserDefaults.observeChanges({ GhosttyAppConfiguration.customConfiguration }) { [weak self] _ in
            self?.update()
        }.store(in: &changes)
        DS.textSizeDidChange.sink { [weak self] in self?.update() }.store(in: &changes)
        update()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update()
    }

    private func makeHeader() -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
        icon.symbolConfiguration = DS.symbolConfiguration(.captionEmphasis)
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        let name = StyledLabel(.captionEmphasis, color: .secondaryLabelColor)
        name.stringValue = "ghostty.conf"
        // Its caption stays while “Copied” confirms: the header does not move.
        let copy = CopyConfigurationButton { [weak self] in
            guard let self else { return }
            copyToPasteboard(contents)
            CopiedIndicator.present(in: window)
        }
        let row = NSStackView()
        row.setViews([icon, name, countLabel], in: .leading)
        row.setViews([copy], in: .trailing)
        row.spacing = DS.Padding.s
        row.edgeInsets = NSEdgeInsets(
            top: DS.Padding.s,
            left: DS.Padding.m,
            bottom: DS.Padding.s,
            right: DS.Padding.m,
        )
        row.setHuggingPriority(.required, for: .vertical)
        let header = FilledView(.quaternaryLabelColor.withAlphaComponent(0.05))
        row.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: header.topAnchor),
            row.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: header.trailingAnchor),
        ])
        return header
    }

    private func update() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        contents = GhosttyAppConfiguration.renderedConfig(for: isDark ? .dark : .light)
        var lines = contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        countLabel.stringValue = String.localizedStringWithFormat(
            NSLocalizedString("%lld lines", comment: "A line count"),
            lines.count,
        )
        let font = DS.font(.code)
        let trailing = NSMutableParagraphStyle()
        trailing.alignment = .right
        numbers.show(NSAttributedString(
            string: lines.indices.map { String($0 + 1) }.joined(separator: "\n"),
            attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: trailing],
        ))
        let text = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            if index > 0 {
                text.append(NSAttributedString(string: "\n"))
            }
            text.append(Self.colored(line))
        }
        let leading = NSMutableParagraphStyle()
        leading.baseWritingDirection = .leftToRight
        text.addAttributes(
            [.font: font, .paragraphStyle: leading],
            range: NSRange(location: 0, length: text.length),
        )
        code.show(text)

        let margin = DS.Padding.m
        numbers.setFrameOrigin(NSPoint(x: margin, y: margin))
        code.setFrameOrigin(NSPoint(x: numbers.frame.maxX + margin, y: margin))
        page.setFrameSize(NSSize(width: code.frame.maxX + margin, height: code.frame.height + 2 * margin))
    }

    private static func colored(_ line: String) -> NSAttributedString {
        guard let separator = line.range(of: " = ") else {
            return NSAttributedString(string: line, attributes: [.foregroundColor: NSColor.secondaryLabelColor])
        }
        let text = NSMutableAttributedString(
            string: String(line[..<separator.lowerBound]),
            attributes: [.foregroundColor: NSColor.controlAccentColor],
        )
        text.append(NSAttributedString(
            string: " = ",
            attributes: [.foregroundColor: NSColor.secondaryLabelColor],
        ))
        text.append(NSAttributedString(
            string: String(line[separator.upperBound...]),
            attributes: [.foregroundColor: NSColor.labelColor],
        ))
        return text
    }
}

/// Lines that are never broken, as large as they come out.
private final class CodeTextView: NSTextView {
    convenience init() {
        self.init(frame: .zero)
        isEditable = false
        drawsBackground = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        isHorizontallyResizable = false
        isVerticallyResizable = false
    }

    func show(_ text: NSAttributedString) {
        guard let textContainer, let layoutManager else { return }
        textStorage?.setAttributedString(text)
        // Wide enough for every line first; right-aligned numbers then need the width they turn out to have.
        textContainer.size = NSSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude)
        let size = text.boundingRect(with: textContainer.size, options: .usesLineFragmentOrigin).size
        textContainer.size = NSSize(width: size.width.rounded(.up) + 1, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        setFrameSize(NSSize(
            width: textContainer.size.width,
            height: layoutManager.usedRect(for: textContainer).height.rounded(.up),
        ))
    }
}

/// A symbol and a caption in the accent colour.
private final class CopyConfigurationButton: NSButton {
    private let handler: () -> Void
    private var changes: Set<AnyCancellable> = []

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        imagePosition = .imageLeading
        imageHugsTitle = true
        isBordered = false
        target = self
        action = #selector(press)
        setAccessibilityLabel(String(localized: "Copy"))
        update()
        DS.textSizeDidChange.sink { [weak self] in self?.update() }.store(in: &changes)
        AppTheme.shared.didChange.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.update() }
            .store(in: &changes)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func update() {
        symbolConfiguration = DS.symbolConfiguration(.captionEmphasis)
        contentTintColor = .controlAccentColor
        attributedTitle = NSAttributedString(string: String(localized: "Copy"), attributes: [
            .font: DS.font(.captionEmphasis),
            .foregroundColor: NSColor.controlAccentColor,
        ])
    }

    @objc private func press() {
        handler()
    }
}
