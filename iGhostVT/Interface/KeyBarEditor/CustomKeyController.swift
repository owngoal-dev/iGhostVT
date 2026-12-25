//
//  CustomKeyController.swift
//  iGhostVT
//

import UIKit

#if !targetEnvironment(macCatalyst)

    /// Makes or edits a custom key: what it sends, and the nickname it shows.
    /// An image dropped anywhere on the page becomes the key's face; nothing on the page says so.
    final class CustomKeyController: UITableViewController {
        private static let placeholder = "|"

        private let isNew: Bool
        private let onSave: (KeyboardBarKey) -> Void
        /// Kept while no nickname is entered: the page has no control for it.
        private let symbolLook: KeyboardBarKeyLook?
        private var pictureName: String?
        private var droppedPicture: UIImage?
        private var fillsWithPicture = false

        private let textField = KeyTextField(accessibilityLabel: String(localized: "Custom Key"))
        private let nicknameField = KeyTextField(accessibilityLabel: String(localized: "Nickname"))
        private let pictureSwitch = KeyBarSwitchCell(style: .default, reuseIdentifier: nil)
        private let deletePicture = KeyBarDestructiveCell(style: .default, reuseIdentifier: nil)
        private lazy var cells: [[UITableViewCell]] = [
            [textField.makeCell()],
            [nicknameField.makeCell(), pictureSwitch, deletePicture],
        ]
        private lazy var saveButton = AccentBarButtonItem(
            title: isNew ? String(localized: "Add") : String(localized: "Save"),
            primaryAction: UIAction { [weak self] _ in self?.save() },
        )

        init(editing key: KeyboardBarKey?, onSave: @escaping (KeyboardBarKey) -> Void) {
            isNew = key == nil
            self.onSave = onSave
            switch key?.look {
            case let .label(label):
                nicknameField.text = label
                symbolLook = nil
            case let .picture(name):
                pictureName = name
                fillsWithPicture = true
                symbolLook = nil
            case let look:
                symbolLook = look
            }
            textField.text = key?.sentText
            super.init(style: .insetGrouped)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            navigationItem.title = isNew ? String(localized: "Custom Key") : String(localized: "Edit Key")
            navigationItem.largeTitleDisplayMode = .never
            navigationItem.leftBarButtonItem = AccentBarButtonItem(
                title: String(localized: "Cancel"),
                primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) },
            )
            // Bold; since iOS 26 it would be a filled button.
            if #unavailable(iOS 26.0) {
                saveButton.style = .done
            }
            navigationItem.rightBarButtonItem = saveButton
            tableView.keyboardDismissMode = .interactive
            tableView.sectionHeaderTopPadding = 0

            nicknameField.placeholder = Self.placeholder
            textField.addAction(UIAction { [weak self] _ in self?.showText() }, for: .editingChanged)
            showText()
            showPicture()
            deletePicture.show(String(localized: "Delete Image"), isEnabled: true)
            tableView.addInteraction(UIDropInteraction(delegate: self))
        }

        private var text: String {
            Self.trimmed(textField.text)
        }

        private var hasPicture: Bool {
            droppedPicture != nil || pictureName != nil
        }

        private static func trimmed(_ text: String?) -> String {
            (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Without a nickname the key shows what it sends.
        private func showText() {
            textField.placeholder = Self.placeholder
            nicknameField.placeholder = text.isEmpty ? Self.placeholder : text
            saveButton.isEnabled = !text.isEmpty
        }

        private func showPicture() {
            pictureSwitch.show(
                String(localized: "Fill with Image"),
                isOn: fillsWithPicture,
            ) { [weak self] in
                self?.fillsWithPicture = $0
            }
        }

        private func setPicture(dropped: UIImage?) {
            let hadPicture = hasPicture
            droppedPicture = dropped
            if dropped == nil {
                pictureName = nil
            }
            fillsWithPicture = dropped != nil
            showPicture()
            guard hasPicture != hadPicture else { return }
            let pictureRows = [IndexPath(row: 1, section: 1), IndexPath(row: 2, section: 1)]
            if hasPicture {
                tableView.insertRows(at: pictureRows, with: .fade)
            } else {
                tableView.deleteRows(at: pictureRows, with: .fade)
            }
        }

        private func save() {
            onSave(makeKey())
            dismiss(animated: true)
        }

        /// A dropped picture is written only here.
        private func makeKey() -> KeyboardBarKey {
            if fillsWithPicture, let name = droppedPicture.flatMap(KeyboardBarPictures.save) ?? pictureName {
                return .custom(text: text, look: .picture(name))
            }
            let nickname = Self.trimmed(nicknameField.text)
            if !nickname.isEmpty {
                return .custom(text: text, look: .label(nickname))
            }
            return symbolLook.map { .custom(text: text, look: $0) } ?? .symbol(text)
        }

        // MARK: - Table

        override func numberOfSections(in _: UITableView) -> Int {
            cells.count
        }

        override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
            section == 1 && !hasPicture ? 1 : cells[section].count
        }

        override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            cells[indexPath.section][indexPath.row]
        }

        override func tableView(_: UITableView, viewForHeaderInSection section: Int) -> UIView? {
            KeyBarCaptionView(
                section == 0 ? String(localized: "Sends") : String(localized: "Nickname"),
                isHeader: true,
                hasSystemSize: true,
            )
        }

        override func tableView(_: UITableView, viewForFooterInSection section: Int) -> UIView? {
            KeyBarCaptionView(
                section == 0
                    ? String(localized: "Sent exactly as typed. A single letter also works with Control.")
                    : String(localized: "The key shows this nickname instead of what it sends. Leave it empty to show the characters themselves."),
                isHeader: false,
            )
        }

        override func tableView(_: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
            cells[indexPath.section][indexPath.row] === deletePicture
        }

        override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            setPicture(dropped: nil)
        }
    }

    extension CustomKeyController: UIDropInteractionDelegate {
        func dropInteraction(_: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
            session.canLoadObjects(ofClass: UIImage.self)
        }

        func dropInteraction(_: UIDropInteraction, sessionDidUpdate _: UIDropSession) -> UIDropProposal {
            UIDropProposal(operation: .copy)
        }

        func dropInteraction(_: UIDropInteraction, performDrop session: UIDropSession) {
            let provider = session.items.lazy.map(\.itemProvider).first { $0.canLoadObject(ofClass: UIImage.self) }
            _ = provider?.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                guard let image = object as? UIImage else { return }
                DispatchQueue.main.async {
                    self?.setPicture(dropped: image)
                }
            }
        }
    }

    /// Takes every character as typed.
    private final class KeyTextField: UITextField, UITextFieldDelegate {
        init(accessibilityLabel: String) {
            super.init(frame: .zero)
            self.accessibilityLabel = accessibilityLabel
            font = UIFontMetrics(forTextStyle: .body)
                .scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .regular))
            adjustsFontForContentSizeCategory = true
            autocapitalizationType = .none
            autocorrectionType = .no
            spellCheckingType = .no
            smartDashesType = .no
            smartQuotesType = .no
            smartInsertDeleteType = .no
            if #available(iOS 17.0, *) {
                inlinePredictionType = .no
            }
            returnKeyType = .done
            clearButtonMode = .whileEditing
            delegate = self
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        /// A row that is all text field, so a tap anywhere in it starts typing.
        func makeCell() -> UITableViewCell {
            let cell = KeyBarCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            cell.row.alignment = .fill
            cell.row.addArrangedSubview(self)
            return cell
        }

        func textFieldShouldReturn(_: UITextField) -> Bool {
            resignFirstResponder()
            return true
        }
    }

#endif
