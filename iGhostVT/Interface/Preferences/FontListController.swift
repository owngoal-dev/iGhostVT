//
//  FontListController.swift
//  iGhostVT
//

#if !targetEnvironment(macCatalyst)
    import UIKit

    /// The terminal's font: Ghostty's own, or an installed one. Those opened in the app can be removed here.
    final class FontListController: SettingsPageController {
        private let fonts = TerminalFonts.shared
        private lazy var standard = SettingsCell("Default") { [fonts] in fonts.choose(nil) }
        private var cells: [URL: SettingsCell] = [:]

        init() {
            super.init(title: String(localized: "Font"))
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            follow(fonts)
        }

        override func makeSections() -> [Section] {
            standard.isChosen = fonts.family == nil
            return [Section(id: "fonts", cells: [standard] + fonts.fonts.map(cell))]
        }

        private func cell(for font: FontPackage) -> SettingsCell {
            let cell = cells[font.folder] ?? SettingsCell(verbatim: font.family)
            cells[font.folder] = cell
            cell.titleLabel.text = font.family
            cell.isChosen = fonts.family == font.family
            cell.onSelect = { [fonts] in fonts.choose(font.family) }
            cell.onRemove = fonts.isRemovable(font) ? { [weak self] in self?.confirmRemoval(of: font) } : nil
            return cell
        }

        /// The word of the question that follows, and of the context menu.
        override func tableView(
            _: UITableView,
            titleForDeleteConfirmationButtonForRowAt _: IndexPath
        ) -> String? {
            String(localized: "Remove")
        }

        private func confirmRemoval(of font: FontPackage) {
            SystemAlert(
                verbatim: String(localized: "Remove the Font “\(font.family)”?"),
                actions: [
                    AlertAction("Cancel", role: .cancel),
                    AlertAction("Remove", role: .destructive) { [fonts] in
                        do {
                            try fonts.remove(font)
                        } catch {
                            AppLog.error(.ghostty, "could not remove the font \(font.identifier): \(error)")
                        }
                    },
                ]
            )
            .present(in: view.window)
        }
    }
#endif
