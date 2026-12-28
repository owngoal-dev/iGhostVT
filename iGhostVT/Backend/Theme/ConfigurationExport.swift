//
//  ConfigurationExport.swift
//  iGhostVT
//

#if os(iOS) && !targetEnvironment(macCatalyst)
    import Combine
    import Foundation

    /// Writes the configuration a new tab gets where a program in a tab can read it: fastfetch takes the terminal's font
    /// and its size from there. The app never reads the file back.
    @MainActor
    enum ConfigurationExport {
        private static let header = """
        # Written by iGhostVT for other programs to read. Changes made here do nothing:
        # use Settings > Ghostty Configuration.

        """

        private static var written: String?
        private static var observations: Set<AnyCancellable> = []

        static func start() {
            UserDefaults.observeChanges({
                [
                    String(TerminalFontSize.base),
                    GhosttyAppConfiguration.customConfiguration,
                    AppearancePreference.current.rawValue,
                ]
            }) { _ in write() }
                .store(in: &observations)
            AppTheme.shared.didChange.sink { write() }.store(in: &observations)
            TerminalFonts.shared.didChange.sink { write() }.store(in: &observations)
            // The system's light or dark is read off a window, and may have changed while the app was away.
            NotificationCenter.default
                .publisher(for: AppActivity.didBecomeActive)
                .sink { _ in
                    MainActor.assumeIsolated { write() }
                }
                .store(in: &observations)
        }

        private static func write() {
            let contents = header
                + GhosttyAppConfiguration.renderedConfig(for: AppearancePreference.isDark ? .dark : .light)
            guard contents != written else { return }
            let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("iGhostVT", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(contents.utf8).write(to: folder.appendingPathComponent("config.ghostty"), options: .atomic)
                written = contents
            } catch {
                AppLog.warning(.ghostty, "Could not write the configuration for other programs: \(error)")
            }
        }
    }
#endif
