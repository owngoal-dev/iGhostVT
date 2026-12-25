//
//  ThemeLook.swift
//  iGhostVT
//

import UIKit

extension UIView {
    /// Makes a view on the theme's background as light or dark as that background is, in the theme's accent. `traits`
    /// are of a view without this: they say which theme is shown. In here, `AppTheme`'s own colors may be the other's.
    func followThemeLook(_ traits: UITraitCollection) {
        let isDarkMode = traits.userInterfaceStyle == .dark
        let isDark = AppTheme.shared.isDark(inDarkMode: isDarkMode)
        overrideUserInterfaceStyle = isDark == isDarkMode ? .unspecified : isDark ? .dark : .light
        tintColor = isDark == isDarkMode ? nil : InterfaceAccent.color.resolvedColor(with: traits)
    }
}
