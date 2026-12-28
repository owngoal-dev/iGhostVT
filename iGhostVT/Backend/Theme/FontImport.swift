//
//  FontImport.swift
//  iGhostVT
//

#if os(iOS) && !targetEnvironment(macCatalyst)
    import Combine
    import UIKit

    /// An opened `.igvtfont` package: asks, installs it, and shows the fonts to choose from.
    @MainActor
    enum FontImport {
        private static var waiting: [SystemAlert: AnyCancellable] = [:]

        static func isPackage(_ url: URL) -> Bool {
            url.isFileURL && url.pathExtension.lowercased() == FontPackage.fileExtension
        }

        static func open(_ url: URL, in window: UIWindow?) {
            guard let window = (window ?? AppWindows.keyWindow ?? UIApplication.shared.connectedWindows.first) as? TerminalWindow else { return }
            present(alert(for: Result { try stage(url) }, in: window), in: window)
        }

        private static func stage(_ url: URL) throws -> FontPackage {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer {
                if isScoped {
                    url.stopAccessingSecurityScopedResource()
                }
                // The system's own copy; a package opened where it is stays there.
                if url.path.contains("/Documents/Inbox/") {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            do {
                return try TerminalFonts.shared.stage(url)
            } catch {
                AppLog.warning(.ghostty, "cannot install the font \(url.lastPathComponent): \(error)")
                throw error
            }
        }

        private static func alert(for staged: Result<FontPackage, Error>, in window: TerminalWindow) -> SystemAlert {
            let fonts = TerminalFonts.shared
            let font: FontPackage
            switch staged {
            case let .success(package): font = package
            case let .failure(error): return refusal(error)
            }
            guard !fonts.isInstalledElsewhere(font) else {
                fonts.discard(font)
                return SystemAlert(
                    verbatim: String(localized: "“\(font.family)” Is Already Installed"),
                    actions: [AlertAction("Done", isDefault: true)]
                )
            }
            let cancel = AlertAction("Cancel", role: .cancel) { fonts.discard(font) }
            let install = { [weak window] in
                do {
                    try fonts.install(font)
                    window?.interface.showSettings(.font)
                } catch {
                    AppLog.error(.ghostty, "could not install the font \(font.identifier): \(error)")
                    present(refusal(error), in: window)
                }
            }
            if let predecessor = fonts.predecessor(of: font) {
                return SystemAlert(
                    title: "Replace the Font “\(font.family)”?",
                    message: "Version \(font.version) will replace version \(predecessor.version).",
                    actions: [cancel, AlertAction("Replace", isDefault: true, handler: install)]
                )
            }
            return SystemAlert(
                verbatim: String(localized: "Install the Font “\(font.family)”?"),
                actions: [cancel, AlertAction("Install", isDefault: true, handler: install)]
            )
        }

        private static func refusal(_ error: Error) -> SystemAlert {
            let reason = switch error {
            case FontPackage.Invalid.newerFormat: String(localized: "This font needs a newer version of iGhostVT.")
            case FontPackage.Invalid.damaged: String(localized: "This font is damaged.")
            default: error.localizedDescription
            }
            return SystemAlert(
                verbatim: String(localized: "Unable to Install This Font"),
                message: reason,
                actions: [AlertAction("Done", isDefault: true)]
            )
        }

        /// After those already up: a window has one alert at a time, and this one would take their place.
        private static func present(_ alert: SystemAlert, in window: UIWindow?) {
            guard let window, SystemAlert.isShowing(in: window) else {
                waiting[alert] = nil
                alert.present(in: window)
                return
            }
            waiting[alert] = NotificationCenter.default.publisher(for: SystemAlert.didDisappear)
                .first()
                // A turn later, once whoever showed the alert has let go of it.
                .receive(on: DispatchQueue.main)
                .sink { [weak window] _ in present(alert, in: window) }
        }
    }
#endif
