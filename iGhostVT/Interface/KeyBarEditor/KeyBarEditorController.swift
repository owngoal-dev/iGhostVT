//
//  KeyBarEditorController.swift
//  iGhostVT
//

import Combine
import UIKit

// The bar it edits is a software-keyboard fixture the library defines only off Catalyst.
#if !targetEnvironment(macCatalyst)

    /// Settings page for the keyboard's accessory bar: which keys it has, and in what order.
    final class KeyBarEditorController: UITableViewController {
        private enum Section {
            case preview
            case bar
            case more
            case reset
            case hardwareKeyboard

            var header: String? {
                switch self {
                case .preview: String(localized: "Preview")
                case .bar: String(localized: "On the Bar")
                case .more: String(localized: "More Keys")
                case .reset, .hardwareKeyboard: nil
                }
            }

            var footer: String? {
                switch self {
                case .preview:
                    String(localized: "The bar above the keyboard shows these keys in this order. Scroll sideways if they do not all fit.")
                case .bar:
                    String(localized: "Drag to reorder, tap a character key to edit it. Removing a standard key returns it to More Keys; dividers and custom keys are deleted.")
                case .more:
                    String(localized: "A custom key types the characters you enter, together with any modifier keys that are switched on.")
                case .reset:
                    nil
                case .hardwareKeyboard:
                    String(localized: "The bar stays down while you type on a hardware keyboard. It comes back with the onscreen keyboard, such as when a keyboard case is folded back.")
                }
            }
        }

        private enum Row: Hashable {
            case preview
            case entry(UUID)
            /// A key the bar can still take; a divider, always.
            case spare(KeyboardBarKey)
            case custom
            case reset
            case hardwareKeyboard
        }

        private let store = KeyboardBarStore.shared
        private lazy var rows = Rows(tableView: tableView) { [weak self] tableView, indexPath, row in
            self?.cell(for: row, at: indexPath, in: tableView)
        }

        private var observations: Set<AnyCancellable> = []

        init() {
            super.init(style: .insetGrouped)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            navigationItem.title = String(localized: "Accessory Keys")
            navigationItem.largeTitleDisplayMode = .never
            // The same as Add Custom Key… under More Keys, which sits below every key on the bar and the spare ones.
            let add = AccentBarButtonItem(
                image: UIImage(systemName: "plus"),
                primaryAction: UIAction { [weak self] _ in self?.editKey(nil) },
            )
            add.accessibilityLabel = String(localized: "Add Custom Key…")
            navigationItem.rightBarButtonItem = add

            tableView.sectionHeaderTopPadding = 0
            tableView.separatorInsetReference = .fromAutomaticInsets
            tableView.allowsSelectionDuringEditing = true
            for type in [
                KeyBarPreviewCell.self,
                KeyBarKeyCell.self,
                KeyBarDestructiveCell.self,
                KeyBarSwitchCell.self,
            ] as [UITableViewCell.Type] {
                tableView.register(type, forCellReuseIdentifier: String(describing: type))
            }
            rows.defaultRowAnimation = .fade
            rows.onMove = { [weak self] in self?.moveEntry(from: $0, to: $1) }
            // The handles are always there, with no Edit button to find first.
            isEditing = true

            refresh()
            // A turn later, when the store itself has the new keys as well.
            store.$entries.dropFirst().receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &observations)
            let hides = KeyboardBarStore.hidesWithHardwareKeyboardKey
            UserDefaults.observeChanges({ UserDefaults.standard.bool(forKey: hides) }) { [weak self] _ in
                self?.refresh()
            }.store(in: &observations)
        }

        // MARK: - Keys

        private func refresh() {
            var snapshot = NSDiffableDataSourceSnapshot<Section, Row>()
            snapshot.appendSections([.preview, .bar, .more, .reset, .hardwareKeyboard])
            snapshot.appendItems([.preview], toSection: .preview)
            snapshot.appendItems(store.entries.map { .entry($0.id) }, toSection: .bar)
            snapshot.appendItems(
                store.availableKeys.map { .spare($0) } + [.spare(.divider), .custom],
                toSection: .more,
            )
            snapshot.appendItems([.reset], toSection: .reset)
            snapshot.appendItems([.hardwareKeyboard], toSection: .hardwareKeyboard)
            if rows.snapshot().numberOfItems > 0 {
                snapshot.reconfigureItems([.preview, .reset, .hardwareKeyboard])
            }
            rows.apply(snapshot, animatingDifferences: view.window != nil)
        }

        private func moveEntry(from source: Int, to destination: Int) {
            var snapshot = rows.snapshot()
            let entries = snapshot.itemIdentifiers(inSection: .bar)
            guard source != destination, entries.indices.contains(source), entries.indices.contains(destination)
            else { return }
            if source < destination {
                snapshot.moveItem(entries[source], afterItem: entries[destination])
            } else {
                snapshot.moveItem(entries[source], beforeItem: entries[destination])
            }
            // The table has already moved the row.
            rows.apply(snapshot, animatingDifferences: false)
            store.move(from: source, to: destination)
        }

        /// The key's editor, or with nil one for a new key.
        private func editKey(_ entry: KeyboardBarStore.Entry?) {
            let editor = CustomKeyController(editing: entry?.key) { [store] key in
                if let entry {
                    store.replace(entry, with: key)
                } else {
                    store.add(key)
                }
            }
            present(UINavigationController(rootViewController: editor), animated: true)
        }

        // MARK: - Rows

        private func cell(for row: Row, at indexPath: IndexPath, in tableView: UITableView) -> UITableViewCell? {
            func dequeue<Cell: UITableViewCell>(_: Cell.Type) -> Cell? {
                tableView.dequeueReusableCell(withIdentifier: String(describing: Cell.self), for: indexPath) as? Cell
            }
            switch row {
            case .preview:
                let cell = dequeue(KeyBarPreviewCell.self)
                cell?.show(store.entries)
                return cell
            case let .entry(id):
                let cell = dequeue(KeyBarKeyCell.self)
                if let entry = store.entries.first(where: { $0.id == id }) {
                    cell?.show(
                        entry.key,
                        .remove,
                        onChange: { [store] in store.remove(entry) },
                        onSelect: entry.key.sentText == nil ? nil : { [weak self] in self?.editKey(entry) },
                    )
                }
                return cell
            case let .spare(key):
                let cell = dequeue(KeyBarKeyCell.self)
                cell?.show(
                    key,
                    .add,
                    note: key == .divider ? String(localized: "Multiple allowed") : nil,
                    onChange: { [store] in store.add(key) },
                    onSelect: nil,
                )
                return cell
            case .custom:
                let cell = dequeue(KeyBarKeyCell.self)
                cell?.show(nil, .add, onChange: nil, onSelect: { [weak self] in self?.editKey(nil) })
                return cell
            case .reset:
                let cell = dequeue(KeyBarDestructiveCell.self)
                cell?.show(String(localized: "Reset to Defaults"), isEnabled: !store.isDefaultArrangement)
                return cell
            case .hardwareKeyboard:
                let cell = dequeue(KeyBarSwitchCell.self)
                cell?.show(
                    String(localized: "Hide with Hardware Keyboard"),
                    isOn: KeyboardBarStore.hidesWithHardwareKeyboard,
                ) { hides in
                    UserDefaults.standard.set(hides, forKey: KeyboardBarStore.hidesWithHardwareKeyboardKey)
                }
                return cell
            }
        }

        /// What a tap on the row does.
        private func action(at indexPath: IndexPath) -> (() -> Void)? {
            switch rows.itemIdentifier(for: indexPath) {
            case let .entry(id):
                guard let entry = store.entries.first(where: { $0.id == id }), entry.key.sentText != nil
                else { return nil }
                return { [weak self] in self?.editKey(entry) }
            case .custom:
                return { [weak self] in self?.editKey(nil) }
            case .reset:
                return store.isDefaultArrangement ? nil : { [store] in store.reset() }
            default:
                return nil
            }
        }

        override func tableView(_: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
            action(at: indexPath) != nil
        }

        override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            action(at: indexPath)?()
        }

        /// The system's own − asks a second time; the rows' does not.
        override func tableView(
            _: UITableView,
            editingStyleForRowAt _: IndexPath,
        ) -> UITableViewCell.EditingStyle {
            .none
        }

        override func tableView(_: UITableView, shouldIndentWhileEditingRowAt _: IndexPath) -> Bool {
            false
        }

        /// A key dragged out of its section stops at the nearer end of it.
        override func tableView(
            _: UITableView,
            targetIndexPathForMoveFromRowAt source: IndexPath,
            toProposedIndexPath proposed: IndexPath,
        ) -> IndexPath {
            if proposed.section == source.section {
                return proposed
            }
            let row = proposed.section < source.section ? 0 : store.entries.count - 1
            return IndexPath(row: row, section: source.section)
        }

        // MARK: - Headers and footers

        override func tableView(_: UITableView, viewForHeaderInSection section: Int) -> UIView? {
            self.section(section)?.header.map { KeyBarCaptionView($0, isHeader: true) }
        }

        override func tableView(_: UITableView, viewForFooterInSection section: Int) -> UIView? {
            self.section(section)?.footer.map { KeyBarCaptionView($0, isHeader: false) }
        }

        private func section(_ index: Int) -> Section? {
            let sections = rows.snapshot().sectionIdentifiers
            return sections.indices.contains(index) ? sections[index] : nil
        }

        private final class Rows: UITableViewDiffableDataSource<Section, Row> {
            var onMove: ((_ source: Int, _ destination: Int) -> Void)?

            private func isEntry(_ indexPath: IndexPath) -> Bool {
                guard case .entry = itemIdentifier(for: indexPath) else { return false }
                return true
            }

            override func tableView(_: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
                isEntry(indexPath)
            }

            override func tableView(_: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
                isEntry(indexPath)
            }

            override func tableView(
                _: UITableView,
                moveRowAt source: IndexPath,
                to destination: IndexPath,
            ) {
                onMove?(source.row, destination.row)
            }
        }
    }

#else

    /// Never shown: the settings on a Mac have no page for a bar it does not have.
    final class KeyBarEditorController: UITableViewController {}

#endif
