//
//  DeviceSheet.swift
//  iGhostVT
//

import AppKit

/// A sheet with a title, a list, and Done.
class DeviceSheet: NSViewController {
    private let heading: String
    let list: DeviceListView

    init(title: String.LocalizationValue, list: DeviceListView) {
        heading = String(localized: title)
        self.list = list
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// `listBar` is under the list, in its frame. `footer` is before Done.
    func makePage(listBar: NSView? = nil, footer: [NSView] = []) -> NSView {
        let title = StyledLabel(.labelEmphasis)
        title.stringValue = heading
        let content = NSStackView(views: [list, listBar].compactMap(\.self))
        content.orientation = .vertical
        content.spacing = 0
        for view in content.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        let frame = SettingsTableFrame(content)
        frame.setContentHuggingPriority(.init(1), for: .vertical)
        let done = SettingsButton.push("Done") { [weak self] in self?.dismiss(nil) }
        let bar = NSStackView()
        bar.spacing = DS.Padding.m
        if let first = footer.first {
            bar.setViews([first], in: .leading)
        }
        bar.setViews(footer.dropFirst() + [done], in: .trailing)

        let page = NSStackView(views: [title, frame, bar])
        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = DS.Padding.m
        let margin = SettingsForm.margin
        page.edgeInsets = NSEdgeInsets(top: margin, left: margin, bottom: margin, right: margin)
        NSLayoutConstraint.activate([
            page.widthAnchor.constraint(equalToConstant: 554),
            page.heightAnchor.constraint(equalToConstant: 370),
            frame.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -2 * margin),
            bar.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -2 * margin),
        ])
        return page
    }

    override func cancelOperation(_: Any?) {
        dismiss(nil)
    }
}

/// The table of a device sheet. A device is known by its id, so its row keeps its selection, and its cell, while others
/// come and go.
final class DeviceListView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    enum Row {
        /// `index` in its own group, for the stripes.
        case device(id: String, index: Int)
        case title(String)

        var id: String {
            switch self {
            case let .device(id, _): id
            // No device's id is empty.
            case .title: ""
            }
        }
    }

    /// Fills in a cell, a new one or the one a device has.
    var configure: (DeviceCell, _ id: String) -> Void = { _, _ in }
    var onSelectionChange: () -> Void = {}
    /// The commands of a right click on a device.
    var menuItems: (_ id: String) -> [NSMenuItem] = { _ in [] }

    var emptyText = "" {
        didSet { emptyLabel.stringValue = emptyText }
    }

    private let table = NSTableView()
    private let emptyLabel = WrappingLabel(.detail, color: .secondaryLabelColor)
    private let makeCell: () -> DeviceCell
    private var rows: [Row] = []
    private var isRestoringSelection = false

    init(allowsMultipleSelection: Bool, makeCell: @escaping () -> DeviceCell) {
        self.makeCell = makeCell
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        table.addTableColumn(NSTableColumn())
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = allowsMultipleSelection
        table.dataSource = self
        table.delegate = self
        table.menu = NSMenu()
        table.menu?.delegate = self
        documentView = table
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -2 * DS.Padding.m),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var isEnabled = true {
        didSet {
            alphaValue = isEnabled ? 1 : 0.5
            table.isEnabled = isEnabled
        }
    }

    // MARK: - Rows

    func show(_ new: [Row]) {
        let selected = Set(selectedIDs)
        let difference = new.map(\.id).difference(from: rows.map(\.id))
        rows = new
        if !difference.isEmpty {
            isRestoringSelection = true
            table.beginUpdates()
            for change in difference {
                switch change {
                case let .remove(offset, _, _): table.removeRows(at: [offset])
                case let .insert(offset, _, _): table.insertRows(at: [offset])
                }
            }
            table.endUpdates()
            // A device that has just been paired changes groups, and keeps its selection.
            table.selectRowIndexes(
                IndexSet(rows.indices.filter { selected.contains(rows[$0].id) }),
                byExtendingSelection: false,
            )
            isRestoringSelection = false
        }
        table.enumerateAvailableRowViews { rowView, row in
            guard rows.indices.contains(row) else { return }
            (rowView as? SettingsTableRowView)?.stripe = stripe(row)
            if let cell = rowView.view(atColumn: 0) as? DeviceCell {
                configure(cell, rows[row].id)
            }
        }
        emptyLabel.isHidden = !rows.isEmpty
        if selected != Set(selectedIDs) {
            onSelectionChange()
        }
    }

    var selectedIDs: [String] {
        table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil }
    }

    func deselectAll() {
        table.deselectAll(nil)
    }

    /// Where a popover about the device points.
    func anchor(of id: String) -> (view: NSView, rect: NSRect)? {
        rows.firstIndex { $0.id == id }.map { (table, table.rect(ofRow: $0)) }
    }

    private func stripe(_ row: Int) -> NSColor {
        if case let .device(_, index) = rows[row] {
            return SettingsTableFrame.stripe(index)
        }
        return .clear
    }

    // MARK: - Table

    func numberOfRows(in _: NSTableView) -> Int {
        rows.count
    }

    func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        // The same whatever the row holds; taller only for a larger text size.
        case .device: max(23, DS.font(.body).boundingRectForFont.height.rounded(.up) + 4)
        case .title: max(18, DS.font(.detail).boundingRectForFont.height.rounded(.up) + 4)
        }
    }

    func tableView(_: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SettingsTableRowView(stripe: stripe(row))
    }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .title(title):
            return DeviceGroupTitle(title)
        case let .device(id, _):
            let cell = makeCell()
            configure(cell, id)
            return cell
        }
    }

    func tableView(_: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .device = rows[row] {
            return true
        }
        return false
    }

    func tableViewSelectionDidChange(_: Notification) {
        if !isRestoringSelection {
            onSelectionChange()
        }
    }
}

extension DeviceListView: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard table.isEnabled, rows.indices.contains(table.clickedRow), case let .device(id, _) = rows[table.clickedRow]
        else { return }
        menu.items = menuItems(id)
    }
}

private final class DeviceGroupTitle: NSView {
    init(_ title: String) {
        super.init(frame: .zero)
        let label = StyledLabel(.detail, color: .secondaryLabelColor)
        label.stringValue = title
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DS.Padding.m),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// A device's name and address, what is known of it, and its buttons, which always show.
class DeviceCell: NSTableCellView {
    private let nameLabel = StyledLabel(.body)
    private var name = ""
    private var address: String?

    init(details: NSView, accessory: NSView) {
        super.init(frame: .zero)
        nameLabel.setContentCompressionResistancePriority(.init(400), for: .horizontal)
        nameLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [nameLabel, details, accessory])
        row.spacing = DS.Padding.s
        row.setCustomSpacing(DS.Padding.s + DS.Padding.m, after: nameLabel)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DS.Padding.m),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DS.Padding.m),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(name: String, address: String?) {
        self.name = name
        self.address = address
        tint()
    }

    final var isSelected: Bool {
        backgroundStyle == .emphasized
    }

    /// Of everything but the name.
    final var dimColor: NSColor {
        isSelected ? .white.withAlphaComponent(0.75) : .secondaryLabelColor
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { tint() }
    }

    func tint() {
        let text = NSMutableAttributedString(string: name, attributes: [
            .foregroundColor: isSelected ? NSColor.white : .labelColor,
        ])
        if let address {
            text.append(NSAttributedString(string: " @\(address)", attributes: [.foregroundColor: dimColor]))
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        text.addAttributes(
            [.font: DS.font(.body), .paragraphStyle: style],
            range: NSRange(location: 0, length: text.length),
        )
        nameLabel.attributedStringValue = text
    }

    static let iconSize = NSSize(width: 14, height: 17)
}
