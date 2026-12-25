//
//  SettingsPageController.swift
//  iGhostVT
//

import Combine
import UIKit

/// A settings page made of cells it keeps: a change of state goes into the cell on screen, and only rows and
/// sections that come or go animate.
class SettingsPageController: UITableViewController {
    struct Section {
        let id: String
        var header: String?
        var footer: String?
        let cells: [UITableViewCell]
    }

    private var sections: [Section] = []
    private lazy var rows = Rows(tableView: tableView) { _, _, cell in cell }
    private var isRefreshPending = false
    private var subscriptions: Set<AnyCancellable> = []

    init(title: String) {
        super.init(style: .insetGrouped)
        navigationItem.title = title
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Brings the cells up to date and says which of them show now.
    func makeSections() -> [Section] {
        []
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.sectionHeaderTopPadding = 0
        tableView.keyboardDismissMode = .onDrag
        tableView.register(SettingsCaptionView.self, forHeaderFooterViewReuseIdentifier: SettingsCaptionView.identifier)
        rows.defaultRowAnimation = .fade
        refresh()
    }

    final func refresh() {
        sections = makeSections()
        var shown: Set<UITableViewCell> = []
        var snapshot = NSDiffableDataSourceSnapshot<String, UITableViewCell>()
        for section in sections {
            snapshot.appendSections([section.id])
            snapshot.appendItems(section.cells.filter { shown.insert($0).inserted })
        }
        // Rows that stay are measured again: their text may take another number of lines.
        snapshot.reconfigureItems(rows.snapshot().itemIdentifiers.filter(shown.contains))
        rows.apply(snapshot, animatingDifferences: view.window != nil)
        refreshCaptions()
    }

    /// Refreshes after `object` has changed, once a turn however many of its properties did.
    final func follow(_ object: some ObservableObject) {
        object.objectWillChange
            .sink { [weak self] _ in self?.setNeedsRefresh() }
            .store(in: &subscriptions)
    }

    /// Refreshes when what `read` takes from the user defaults changes, here or anywhere else.
    final func follow(_ read: @escaping @Sendable () -> [String]) {
        UserDefaults.observeChanges(read) { [weak self] _ in self?.setNeedsRefresh() }
            .store(in: &subscriptions)
    }

    private func setNeedsRefresh() {
        guard !isRefreshPending else { return }
        isRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isRefreshPending = false
            refresh()
        }
    }

    /// A row that opens another page.
    final func link(_ title: String.LocalizationValue, to page: @escaping () -> UIViewController) -> SettingsCell {
        link(verbatim: String(localized: title), to: page)
    }

    final func link(verbatim title: String, to page: @escaping () -> UIViewController) -> SettingsCell {
        let cell = SettingsCell(verbatim: title) { [weak self] in
            self?.navigationController?.pushViewController(page(), animated: true)
        }
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    // MARK: - Headers and footers

    private func refreshCaptions() {
        var isResized = false
        for (index, section) in sections.enumerated() where index < tableView.numberOfSections {
            for (view, text) in [
                (tableView.headerView(forSection: index), section.header),
                (tableView.footerView(forSection: index), section.footer),
            ] {
                guard let view = view as? SettingsCaptionView, let text, view.text != text else { continue }
                view.text = text
                isResized = true
            }
        }
        if isResized {
            tableView.performBatchUpdates(nil)
        }
    }

    private func caption(_ text: String?, isHeader: Bool) -> UIView? {
        guard let text else { return nil }
        let view = tableView.dequeueReusableHeaderFooterView(withIdentifier: SettingsCaptionView.identifier)
        guard let view = view as? SettingsCaptionView else { return nil }
        view.isHeader = isHeader
        view.text = text
        return view
    }

    override func tableView(_: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        sections.indices.contains(section) ? caption(sections[section].header, isHeader: true) : nil
    }

    override func tableView(_: UITableView, viewForFooterInSection section: Int) -> UIView? {
        sections.indices.contains(section) ? caption(sections[section].footer, isHeader: false) : nil
    }

    // MARK: - Rows

    private func cell(at indexPath: IndexPath) -> SettingsCell? {
        rows.itemIdentifier(for: indexPath) as? SettingsCell
    }

    override func tableView(_: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        guard let cell = cell(at: indexPath) else { return false }
        return cell.onSelect != nil && cell.isEnabled
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let cell = cell(at: indexPath) else { return }
        // A row that opened a page stays selected until the page is left.
        if cell.accessoryType != .disclosureIndicator {
            tableView.deselectRow(at: indexPath, animated: true)
        }
        cell.onSelect?()
    }

    override func tableView(
        _: UITableView,
        editingStyleForRowAt indexPath: IndexPath
    ) -> UITableViewCell.EditingStyle {
        cell(at: indexPath)?.onRemove == nil ? .none : .delete
    }

    override func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let remove = cell(at: indexPath)?.onRemove else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(
                    title: String(localized: "Remove"),
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { _ in remove() },
            ])
        }
    }

    private final class Rows: UITableViewDiffableDataSource<String, UITableViewCell> {
        override func tableView(_: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
            (itemIdentifier(for: indexPath) as? SettingsCell)?.onRemove != nil
        }

        /// The row itself goes once the model no longer has it.
        override func tableView(
            _: UITableView,
            commit _: UITableViewCell.EditingStyle,
            forRowAt indexPath: IndexPath
        ) {
            (itemIdentifier(for: indexPath) as? SettingsCell)?.onRemove?()
        }
    }
}

/// A section's header or footer: small, secondary and never in capitals.
private final class SettingsCaptionView: UITableViewHeaderFooterView {
    static let identifier = "caption"

    var isHeader = true
    var text = "" {
        didSet { show() }
    }

    override func updateConfiguration(using state: UIViewConfigurationState) {
        super.updateConfiguration(using: state)
        show()
    }

    private func show() {
        var content = isHeader ? UIListContentConfiguration.groupedHeader() : .groupedFooter()
        content.text = text
        content.textProperties.font = DS.font(isHeader ? .caption : .detail)
        content.textProperties.transform = .none
        contentConfiguration = content
    }
}
