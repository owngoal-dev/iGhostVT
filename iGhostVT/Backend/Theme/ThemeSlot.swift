//
//  ThemeSlot.swift
//  iGhostVT
//

import Foundation

/// Which appearance slot a picked theme lands in.
enum ThemeSlot {
    case light
    case dark

    var title: String {
        self == .light ? String(localized: "Light Theme") : String(localized: "Dark Theme")
    }

    @MainActor
    var defaultName: String {
        self == .light ? AppTheme.defaultLightName : AppTheme.defaultDarkName
    }

    func selectedName(in selection: AppTheme.Selection) -> String? {
        self == .light ? selection.lightName : selection.darkName
    }

    @MainActor
    func effectiveName(in selection: AppTheme.Selection) -> String {
        selectedName(in: selection) ?? defaultName
    }

    @MainActor
    func select(_ name: String, in theme: AppTheme) {
        switch self {
        case .light: theme.selection.lightName = name
        case .dark: theme.selection.darkName = name
        }
    }

    /// Chosen theme name, or the default with a localized `(Default)` marker.
    @MainActor
    func label(in selection: AppTheme.Selection) -> String {
        if let chosen = selectedName(in: selection) {
            return chosen
        }
        return String(
            format: NSLocalizedString("%@ (Default)", comment: "Theme name plus the default marker"),
            defaultName,
        )
    }
}
