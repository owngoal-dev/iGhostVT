//
//  AppearancePreference.swift
//  iGhostVT
//

import SwiftUI
import UIKit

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

    var userInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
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
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?.traitCollection.userInterfaceStyle == .dark
        }
    }

    @MainActor
    static func applyToWindows() {
        let preference = current
        #if os(macOS) || targetEnvironment(macCatalyst)
            preference.applyToApplication()
        #endif
        for window in UIApplication.shared.connectedWindows where window.overrideUserInterfaceStyle != preference.userInterfaceStyle {
            window.overrideUserInterfaceStyle = preference.userInterfaceStyle
        }
    }
}

extension UIApplication {
    @MainActor
    var connectedWindows: [UIWindow] {
        connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    }
}

#if os(macOS) || targetEnvironment(macCatalyst)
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

/// Keeps every window's style in step with the preference as it changes.
private struct InterfaceAppearanceModifier: ViewModifier {
    @AppStorage(AppearancePreference.key) private var rawValue = AppearancePreference.system.rawValue

    func body(content: Content) -> some View {
        content
            .onAppear(perform: AppearancePreference.applyToWindows)
            .onChange(of: rawValue) { _ in
                AppearancePreference.applyToWindows()
            }
    }
}

extension View {
    /// Applies the light / dark preference; goes at the root of every
    /// hosting controller, beside `interfaceAccent()`.
    func interfaceAppearance() -> some View {
        modifier(InterfaceAppearanceModifier())
    }
}
