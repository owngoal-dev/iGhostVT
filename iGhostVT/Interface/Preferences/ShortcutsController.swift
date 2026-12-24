//
//  ShortcutsController.swift
//  iGhostVT
//

import UIKit

/// A switch for each keyboard shortcut, and one for Control-Space between keyboard languages.
final class ShortcutsController: SettingsPageController {
    private let groups = ShortcutGroup.allCases.map { group in
        (title: group.title, rows: KeyShortcuts.listed(in: group).map { shortcut in
            (shortcut: shortcut, cell: ShortcutsController.row(shortcut.title, keys: shortcut.display) { isOn in
                KeyShortcuts.setEnabled(isOn, for: shortcut)
            })
        })
    }

    private let inputSource = ShortcutsController.row(
        String(localized: "Switch Keyboard Language"),
        keys: "⌃" + NSLocalizedString("Space", comment: "Key name: the space bar")
    ) { isOn in
        UserDefaults.standard.set(isOn, forKey: InputSourceSwitch.key)
    }

    init() {
        super.init(title: String(localized: "Shortcuts"))
    }

    private static func row(
        _ title: String,
        keys: String,
        onChange: @escaping (Bool) -> Void
    ) -> SettingsSwitchCell {
        let cell = SettingsSwitchCell(verbatim: title, onChange: onChange)
        cell.value = keys
        cell.valueLabel.numberOfLines = 1
        cell.valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        return cell
    }

    override func makeSections() -> [Section] {
        inputSource.isOn = InputSourceSwitch.isEnabled
        return groups.enumerated().map { index, group in
            Section(id: "group \(index)", header: group.title, cells: group.rows.map { row in
                row.cell.isOn = row.shortcut.isEnabled
                return row.cell
            })
        } + [
            Section(
                id: "system",
                header: String(localized: "System"),
                footer: String(
                    localized: "With more than one keyboard language added, Control-Space switches between them."
                ),
                cells: [inputSource]
            ),
            Section(
                id: "note",
                footer: String(
                    localized: "A shortcut that is off hands its key to the program running in the terminal. Escape always reaches the terminal."
                ),
                cells: []
            ),
        ]
    }
}
