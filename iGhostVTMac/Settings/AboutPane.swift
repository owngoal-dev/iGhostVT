//
//  AboutPane.swift
//  iGhostVT
//

import AppKit
import Combine

/// The app's name and version over every license it ships under.
final class AboutPane: NSViewController {
    private let license = LicenseTextView()

    override func loadView() {
        let icon = AboutIconView()
        let name = StyledLabel(.title)
        name.stringValue = "iGhostVT"
        let version = StyledLabel(.detail, color: .secondaryLabelColor)
        version.stringValue = "\(String(localized: "Version")) \(AppVersion.description)"
        let header = NSStackView(views: [icon, name, version])
        header.orientation = .vertical
        header.spacing = DS.Padding.xs
        header.setHuggingPriority(.required, for: .vertical)
        let licenses = makeLicenses()

        let page = NSView()
        for view in [header, licenses] {
            view.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(view)
        }
        let margin = SettingsForm.margin
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: page.topAnchor, constant: DS.Padding.l),
            header.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            licenses.topAnchor.constraint(equalTo: header.bottomAnchor, constant: DS.Padding.l),
            licenses.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: margin),
            licenses.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -margin),
            licenses.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -margin),
        ])
        view = page
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // As it gets its width, the text scrolls its margin away to keep the first line at the top.
        license.scrollToTop()
    }

    private func makeLicenses() -> NSView {
        let entries = LicenseCatalog.entries
        guard !entries.isEmpty else {
            let label = StyledLabel(.detail, color: .secondaryLabelColor)
            label.stringValue = String(localized: "No license information is available.")
            let page = NSView()
            label.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: page.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: page.centerYAnchor),
            ])
            return page
        }
        let list = LicenseListView(entries) { [license] in license.show($0) }
        let listFrame = SettingsTableFrame(list)
        listFrame.widthAnchor.constraint(equalToConstant: 162).isActive = true
        let row = NSStackView(views: [listFrame, SettingsTableFrame(license)])
        row.spacing = DS.Padding.m
        for view in row.arrangedSubviews {
            view.heightAnchor.constraint(equalTo: row.heightAnchor).isActive = true
        }
        list.selectFirst()
        return row
    }
}

/// Shaped the way the Dock draws an app icon.
private final class AboutIconView: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.contentsGravity = .resizeAspect
        setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 49),
            heightAnchor.constraint(equalToConstant: 49),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        layer?.contents = NSImage(named: "AlertIcon")
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
    }
}

private final class LicenseListView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let entries: [LicenseEntry]
    private let onSelect: (LicenseEntry) -> Void
    private let table = NSTableView()
    private var textSize: AnyCancellable?

    init(_ entries: [LicenseEntry], onSelect: @escaping (LicenseEntry) -> Void) {
        self.entries = entries
        self.onSelect = onSelect
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        table.addTableColumn(NSTableColumn())
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.allowsEmptySelection = false
        table.usesAutomaticRowHeights = true
        table.dataSource = self
        table.delegate = self
        documentView = table
        textSize = DS.textSizeDidChange.sink { [table] in
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0 ..< table.numberOfRows))
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func selectFirst() {
        // The table has selected it by itself, without telling.
        onSelect(entries[0])
    }

    func numberOfRows(in _: NSTableView) -> Int {
        entries.count
    }

    func tableView(_: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SettingsTableRowView(stripe: SettingsTableFrame.stripe(row))
    }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        LicenseCell(entries[row])
    }

    func tableViewSelectionDidChange(_: Notification) {
        guard entries.indices.contains(table.selectedRow) else { return }
        onSelect(entries[table.selectedRow])
    }
}

private final class LicenseCell: NSTableCellView {
    private let name = StyledLabel(.body)
    private let summary = StyledLabel(.caption, color: .secondaryLabelColor)

    init(_ entry: LicenseEntry) {
        super.init(frame: .zero)
        name.stringValue = entry.name
        summary.stringValue = entry.shortSummary
        let column = NSStackView(views: [name, summary])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 1.5
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        for label in [name, summary] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: DS.Padding.xs + 1.5),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -(DS.Padding.xs + 1.5)),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DS.Padding.m),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DS.Padding.m),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let isSelected = backgroundStyle == .emphasized
            name.textColor = isSelected ? .white : .labelColor
            summary.textColor = isSelected ? .white.withAlphaComponent(0.7) : .secondaryLabelColor
        }
    }
}

/// A striped row whose selection keeps the accent colour while the keyboard is elsewhere.
final class SettingsTableRowView: NSTableRowView {
    var stripe: NSColor {
        didSet { needsDisplay = true }
    }

    init(stripe: NSColor) {
        self.stripe = stripe
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isEmphasized: Bool {
        get { true }
        set {}
    }

    override func drawBackground(in _: NSRect) {
        stripe.setFill()
        bounds.fill(using: .sourceOver)
    }

    override func drawSelection(in _: NSRect) {
        NSColor.controlAccentColor.setFill()
        bounds.fill()
    }
}

/// One license in full, wrapped to the width there is.
private final class LicenseTextView: NSScrollView {
    private let text = NSTextView()
    private var entry: LicenseEntry?
    private var changes: Set<AnyCancellable> = []

    init() {
        super.init(frame: .zero)
        drawsBackground = true
        backgroundColor = SettingsTableFrame.stripe(1)
        hasVerticalScroller = true
        autohidesScrollers = true
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.autoresizingMask = .width
        text.isVerticallyResizable = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.lineFragmentPadding = 0
        text.textContainerInset = NSSize(width: DS.Padding.l, height: DS.Padding.l)
        documentView = text
        DS.textSizeDidChange.sink { [weak self] in
            guard let self, let entry else { return }
            show(entry)
        }.store(in: &changes)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ entry: LicenseEntry) {
        self.entry = entry
        let content = NSMutableAttributedString(string: entry.name + "\n", attributes: [
            .font: DS.font(.title), .foregroundColor: NSColor.labelColor,
        ])
        content.append(NSAttributedString(string: entry.summary + "\n", attributes: [
            .font: DS.font(.detail), .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        if let homepage = entry.homepage {
            content.append(NSAttributedString(string: homepage.absoluteString + "\n", attributes: [
                .font: DS.font(.detail), .link: homepage,
            ]))
        }
        content.append(NSAttributedString(string: "\n" + entry.text, attributes: [
            .font: DS.font(.code), .foregroundColor: NSColor.labelColor,
        ]))
        text.textStorage?.setAttributedString(content)
        scrollToTop()
    }

    func scrollToTop() {
        text.scroll(.zero)
    }
}
