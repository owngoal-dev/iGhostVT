//
//  KeyboardPane.swift
//  iGhostVT
//

import AppKit
import Combine

/// The shortcuts by menu section; the keys of one that is off go to the terminal.
final class KeyboardPane: NSViewController {
    private let recorder = ShortcutRecorder()
    private var rows: [ShortcutRow] = []
    private let warning = NSImageView()
    private let status = WrappingLabel(.detail)
    private let statusSpace = NSLayoutGuide()
    private lazy var statusHeight = statusSpace.heightAnchor.constraint(equalToConstant: 0)
    private var changes: Set<AnyCancellable> = []

    override func loadView() {
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 0
        list.edgeInsets.bottom = DS.Padding.s
        list.setHuggingPriority(.required, for: .vertical)
        for group in ShortcutGroup.allCases {
            let title = ShortcutGroupTitle(group.title)
            list.addArrangedSubview(title)
            title.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            for (index, shortcut) in KeyShortcuts.listed(in: group).enumerated() {
                let row = ShortcutRow(shortcut, recorder: recorder, stripe: SettingsTableFrame.stripe(index))
                rows.append(row)
                list.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            }
        }
        let scroll = TopAlignedScrollView(list)
        list.translatesAutoresizingMaskIntoConstraints = false
        let frame = SettingsTableFrame(scroll)

        warning.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        warning.contentTintColor = .systemYellow
        warning.setAccessibilityElement(false)
        warning.setContentHuggingPriority(.required, for: .horizontal)
        let statusRow = NSStackView(views: [warning, status])
        statusRow.alignment = .firstBaseline
        statusRow.distribution = .fill
        statusRow.spacing = DS.Padding.xs
        let restore = SettingsButton.push("Restore Defaults") { [recorder] in recorder.restoreDefaults() }

        let page = NSView()
        page.addLayoutGuide(statusSpace)
        for view in [frame, statusRow, restore] {
            view.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(view)
        }
        let margin = SettingsForm.margin
        statusHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            frame.topAnchor.constraint(equalTo: page.topAnchor, constant: margin),
            frame.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: margin),
            frame.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -margin),
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            restore.topAnchor.constraint(equalTo: frame.bottomAnchor, constant: DS.Padding.m),
            restore.trailingAnchor.constraint(equalTo: frame.trailingAnchor),
            restore.bottomAnchor.constraint(lessThanOrEqualTo: page.bottomAnchor, constant: -margin),
            statusRow.topAnchor.constraint(equalTo: restore.topAnchor),
            statusRow.leadingAnchor.constraint(equalTo: frame.leadingAnchor),
            statusRow.trailingAnchor.constraint(equalTo: restore.leadingAnchor, constant: -DS.Padding.m),
            statusRow.bottomAnchor.constraint(lessThanOrEqualTo: page.bottomAnchor, constant: -margin),
            statusHeight,
            page.bottomAnchor.constraint(greaterThanOrEqualTo: statusSpace.bottomAnchor, constant: margin),
            statusSpace.topAnchor.constraint(equalTo: restore.topAnchor),
        ])
        view = page
        scale()

        recorder.onChange = { [weak self] in self?.update() }
        update()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        recorder.refreshTakenKeys()
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [recorder] _ in recorder.refreshTakenKeys() }
            .store(in: &changes)
        DS.textSizeDidChange.sink { [weak self] in self?.scale() }.store(in: &changes)
        scale()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        changes = []
        recorder.stopRecording()
    }

    private func scale() {
        warning.symbolConfiguration = DS.symbolConfiguration(.detail)
        // Two lines: the table keeps its height whatever the status says.
        statusHeight.constant = (2 * DS.font(.detail).boundingRectForFont.height).rounded(.up)
    }

    private func update() {
        rows.forEach { $0.update() }
        warning.isHidden = recorder.notice == nil
        if let notice = recorder.notice {
            status.textColor = .labelColor
            status.stringValue = notice
        } else {
            status.textColor = .secondaryLabelColor
            status.stringValue = if let recording = recorder.recording {
                String(localized: "Press the keys for “\(recording.title)”. Escape cancels.")
            } else {
                String(localized: "Click keys to change them.")
            }
        }
    }
}

private final class ShortcutGroupTitle: NSView {
    init(_ title: String) {
        super.init(frame: .zero)
        let label = StyledLabel(.captionEmphasis, color: .secondaryLabelColor)
        label.stringValue = title
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: DS.Padding.m),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DS.Padding.xs),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DS.Padding.m),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// One shortcut: on or off, its keys, and what is in their way.
private final class ShortcutRow: NSView {
    private let shortcut: KeyShortcut
    private let recorder: ShortcutRecorder
    private let checkbox: SettingsButton
    private let restore: SettingsButton
    private let warning = NSImageView()
    private let keys: ShortcutKeysButton

    init(_ shortcut: KeyShortcut, recorder: ShortcutRecorder, stripe: NSColor) {
        self.shortcut = shortcut
        self.recorder = recorder
        checkbox = .checkbox(verbatim: shortcut.title) { _ in recorder.toggle(shortcut) }
        restore = .icon("arrow.uturn.backward", "Restore Default") { recorder.restoreDefault(shortcut) }
        keys = ShortcutKeysButton { recorder.record(shortcut) }
        super.init(frame: .zero)
        warning.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        warning.contentTintColor = .systemYellow
        warning.setContentHuggingPriority(.required, for: .horizontal)
        checkbox.setContentHuggingPriority(.init(1), for: .horizontal)
        let background = FilledView(stripe)
        let row = NSStackView(views: [checkbox, restore, warning, keys])
        row.spacing = DS.Padding.m
        for view in [background, row] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor, constant: DS.Padding.xs),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DS.Padding.xs),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DS.Padding.m),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DS.Padding.m),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update() {
        // A click has ticked it already, also when the shortcut could not be turned on.
        checkbox.isOn = shortcut.isEnabled
        restore.isHidden = !shortcut.isCustomized
        let text = recorder.warning(for: shortcut)
        warning.isHidden = text == nil
        warning.toolTip = text
        warning.setAccessibilityLabel(text)
        keys.show(shortcut, isRecording: recorder.isRecording(shortcut))
    }

    /// The checkbox answers a click anywhere along its row, not only on its title.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self || hit is NSStackView || hit is FilledView ? checkbox : hit
    }
}

private final class ShortcutKeysButton: NSButton {
    private let handler: () -> Void
    private let caption = StyledLabel(.body)
    private var isRecording = false
    private var changes: Set<AnyCancellable> = []

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        title = ""
        isBordered = false
        refusesFirstResponder = true
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        target = self
        action = #selector(press)
        caption.alignment = .center
        // Keys read ⌘1 in every language.
        caption.baseWritingDirection = .leftToRight
        caption.setAccessibilityElement(false)
        caption.translatesAutoresizingMaskIntoConstraints = false
        addSubview(caption)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 43),
            caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DS.Padding.s),
            caption.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DS.Padding.s),
            caption.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            caption.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        round()
        DS.textSizeDidChange.sink { [weak self] in self?.round() }.store(in: &changes)
        NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)
            .sink { [weak self] _ in self?.needsDisplay = true }
            .store(in: &changes)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ shortcut: KeyShortcut, isRecording: Bool) {
        self.isRecording = isRecording
        caption.stringValue = isRecording ? String(localized: "Type Shortcut") : shortcut.display
        caption.textColor = isRecording ? .controlAccentColor : shortcut.isEnabled ? .labelColor : .secondaryLabelColor
        setAccessibilityLabel("\(shortcut.title) \(shortcut.display)")
        setAccessibilityValue(isRecording ? caption.stringValue : nil)
        needsDisplay = true
    }

    private func round() {
        let body = DS.font(.body)
        caption.font = body.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 0) } ?? body
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        layer?.cornerRadius = DS.Radius.s
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        layer?.borderWidth = isRecording ? 1.5 : 0
        layer?.borderColor = NSColor.controlAccentColor.cgColor
    }

    @objc private func press() {
        handler()
    }
}
