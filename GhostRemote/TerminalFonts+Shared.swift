import Foundation

extension TerminalFonts {
    /// Only the packages opened here, in the app's own container.
    static let shared = TerminalFonts(
        own: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fonts", isDirectory: true),
        managed: nil
    )
}
