//
//  AppearancePreference.swift
//  iGhostVT
//

import Foundation

/// App-wide light/dark override applied to every window (and `NSApp.appearance` on Mac).
enum AppearancePreference: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let key = "Interface.appearance"

    var id: String {
        rawValue
    }

    static var current: AppearancePreference {
        UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .system
    }

    static func title(for rawValue: String) -> String {
        (Self(rawValue: rawValue) ?? .system).title
    }

    var title: String {
        switch self {
        case .system: String(localized: "Match System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }

    /// Whether a terminal shows its dark theme now: the held choice, or
    /// the system's, which a window scene's traits carry (the override is
    /// the window's, below the scene).
    @MainActor
    static var isDark: Bool {
        switch current {
        case .light: false
        case .dark: true
        case .system:
            isSystemDark
        }
    }

    @MainActor
    private static var isSystemDark: Bool {
        #if os(macOS)
            NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        #else
            let scenes = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .filter { $0.session.role == .windowApplication }
            let scene = scenes.first { $0.activationState == .foregroundActive }
                ?? scenes.first { $0.activationState == .foregroundInactive }
                ?? scenes.first
            if let style = scene?.traitCollection.userInterfaceStyle, style != .unspecified {
                return style == .dark
            }
            let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first
            return window?.traitCollection.userInterfaceStyle == .dark
        #endif
    }

    /// Windows already open. A new one calls this for itself.
    @MainActor
    static func applyToWindows() {
        let preference = current
        #if os(macOS)
            NSApp.appearance = preference.appearance
        #else
            #if targetEnvironment(macCatalyst)
                preference.applyToApplication()
            #endif
            for window in UIApplication.shared.connectedWindows where window.overrideUserInterfaceStyle != preference.userInterfaceStyle {
                window.overrideUserInterfaceStyle = preference.userInterfaceStyle
            }
        #endif
    }

    #if os(macOS)
        private var appearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    #else
        var userInterfaceStyle: UIUserInterfaceStyle {
            switch self {
            case .system: .unspecified
            case .light: .light
            case .dark: .dark
            }
        }
    #endif
}

#if targetEnvironment(macCatalyst)
    private extension AppearancePreference {
        /// Syncs `NSApp.appearance` via ObjC runtime so AppKit menus/toolbars match UIKit windows.
        var appKitAppearanceName: String? {
            switch self {
            case .system: nil
            case .light: "NSAppearanceNameAqua"
            case .dark: "NSAppearanceNameDarkAqua"
            }
        }

        @MainActor
        func applyToApplication() {
            guard let applicationClass = NSClassFromString("NSApplication") as? NSObject.Type,
                  let appearanceClass = NSClassFromString("NSAppearance") as? NSObject.Type,
                  let application = applicationClass.value(forKey: "sharedApplication") as? NSObject
            else { return }
            let setter = sel_registerName("setAppearance:")
            guard application.responds(to: setter) else { return }
            let appearance = appKitAppearanceName.flatMap { name in
                appearanceClass.perform(sel_registerName("appearanceNamed:"), with: name)?.takeUnretainedValue()
            }
            application.perform(setter, with: appearance)
        }
    }
#endif
