//
//  SettingsHomeController.swift
//  iGhostVT
//

import UIKit

/// The first settings page: display, sessions, keyboard and about.
final class SettingsHomeController: SettingsPageController {
    private let recents = RecentDirectoryStore.shared
    private let appearance = SettingsMenuCell("Appearance")
    private let textSize = SettingsStepperCell("Text Size", range: TerminalFontSize.range) { size in
        UserDefaults.standard.set(size, forKey: TerminalFontSize.key)
    }

    #if !targetEnvironment(macCatalyst) && !GHOST_REMOTE
        private let font = SettingsMenuCell("Font")
    #endif

    private let recentDirectories = SettingsSwitchCell("Recent Directories") { isOn in
        RecentDirectoryStore.shared.isEnabled = isOn
    }

    private let backgroundActivities = SettingsSwitchCell("Background Activities") { isOn in
        UserDefaults.standard.set(isOn, forKey: SessionKeepAlive.key)
    }

    private lazy var lightTheme = themeLink(.light)
    private lazy var darkTheme = themeLink(.dark)
    private lazy var remoteAccess = link("Remote Access") { RemoteAccessController() }
    private lazy var accessoryKeys = link("Accessory Keys") { KeyBarEditorController() }
    private lazy var shortcuts = link("Shortcuts") { ShortcutsController() }
    private lazy var version: SettingsCell = {
        let cell = SettingsCell("Version")
        cell.value = AppVersion.description
        return cell
    }()

    private lazy var licenses = link("Licenses") { LicensesController() }
    private lazy var configuration = link("Ghostty Configuration") { GhosttyConfigurationController() }
    private lazy var advanced = link("Advanced") { AdvancedSettingsController() }

    init() {
        super.init(title: String(localized: "Settings"))
    }

    override func viewDidLoad() {
        #if !targetEnvironment(macCatalyst) && !GHOST_REMOTE
            TerminalFonts.shared.rescan()
            follow(TerminalFonts.shared)
        #endif
        super.viewDidLoad()
        follow(AppTheme.shared)
        follow(recents)
        follow {
            [
                AppearancePreference.current.rawValue,
                String(TerminalFontSize.base),
                String(SessionKeepAlive.isEnabled),
                String(SessionKeepAlive.isHeldByRemoteAccess),
            ]
        }
    }

    override func makeSections() -> [Section] {
        let isHeld = SessionKeepAlive.isHeldByRemoteAccess
        appearance.show(AppearancePreference.current.title, menu: appearanceMenu())
        lightTheme.value = ThemeSlot.light.label(in: AppTheme.shared.selection)
        darkTheme.value = ThemeSlot.dark.label(in: AppTheme.shared.selection)
        textSize.show(TerminalFontSize.base, as: TerminalFontSize.formatted(TerminalFontSize.base))
        recentDirectories.isOn = recents.isEnabled
        backgroundActivities.isOn = SessionKeepAlive.isEnabled
        backgroundActivities.isEnabled = !isHeld
        return [
            Section(
                id: "display",
                header: String(localized: "Display"),
                footer: String(
                    localized: "Every tab follows Text Size. A tab you make bigger or smaller keeps the difference until you choose Actual Size."
                ),
                cells: [appearance, lightTheme, darkTheme] + fontCells() + [textSize]
            ),
            Section(
                id: "sessions",
                header: String(localized: "Sessions"),
                footer: AppEdition.isRemoteOnly ? nil : SessionKeepAlive.note(heldByRemoteAccess: isHeld),
                // Ghost Remote has no shells of its own to keep, and leads with the devices it opens.
                cells: AppEdition.isRemoteOnly
                    ? [remoteAccess, recentDirectories]
                    : [recentDirectories, backgroundActivities, remoteAccess]
            ),
            Section(id: "keyboard", header: String(localized: "Keyboard"), cells: [accessoryKeys, shortcuts]),
            Section(
                id: "about",
                header: String(localized: "About"),
                cells: [version, licenses, configuration, advanced]
            ),
        ]
    }

    private func themeLink(_ slot: ThemeSlot) -> SettingsCell {
        let cell = link(verbatim: slot.title) { ThemeListController(slot: slot) }
        cell.valueLabel.setContentCompressionResistancePriority(.defaultHigh - 1, for: .horizontal)
        cell.valueLabel.lineBreakMode = .byTruncatingMiddle
        return cell
    }

    /// The row is there while a package has a font to choose.
    private func fontCells() -> [SettingsCell] {
        #if !targetEnvironment(macCatalyst) && !GHOST_REMOTE
            let fonts = TerminalFonts.shared
            guard !fonts.families.isEmpty else { return [] }
            let defaultTitle = String(localized: "Default")
            let choices = [nil] + fonts.families.map(Optional.some)
            font.show(fonts.family ?? defaultTitle, menu: UIMenu(children: choices.map { family in
                UIAction(title: family ?? defaultTitle, state: family == fonts.family ? .on : .off) { _ in
                    fonts.choose(family)
                }
            }))
            return [font]
        #else
            return []
        #endif
    }

    private func appearanceMenu() -> UIMenu {
        UIMenu(children: AppearancePreference.allCases.map { choice in
            UIAction(title: choice.title, state: choice == .current ? .on : .off) { _ in
                UserDefaults.standard.set(choice.rawValue, forKey: AppearancePreference.key)
            }
        })
    }
}
