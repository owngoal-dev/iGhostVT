import Foundation
import UniformTypeIdentifiers

/// What a dropped or pasted item is, read from the types it registers: a file to hand over by its path, a link, or text.
struct DropContent {
    /// The representation to load as a file; nil for a link or text.
    let fileType: UTType?
    let hasFileURL: Bool
    let isText: Bool
    let isLink: Bool

    /// Rich text as a pasteboard carries it. No file is dragged as these next to plain text: a selection is.
    private static let selectionTypes = ["com.apple.flat-rtfd", "com.apple.webarchive"].compactMap(UTType.init)

    init?(typeIdentifiers: [String], suggestedName: String?) {
        let types = typeIdentifiers.compactMap(UTType.init).filter { !$0.isDynamic }
        let hasText = types.contains { $0.conforms(to: .text) }
        // A text file has a name, dragged text has none.
        let isNamed = !(suggestedName ?? "").isEmpty
        let isText = hasText && (!isNamed || types.contains(where: Self.selectionTypes.contains))
        self.isText = isText
        hasFileURL = types.contains { $0.conforms(to: .fileURL) }
        isLink = types.contains { $0.conforms(to: .url) && !$0.conforms(to: .fileURL) }

        let file = types.first { $0.conforms(to: .item) && !$0.conforms(to: .url) && (!isText || !$0.conforms(to: .text)) }
        if let image = types.first(where: { $0.conforms(to: .image) }) {
            fileType = image
        } else if !hasFileURL, isText || (isLink && file?.conforms(to: .text) == true) {
            // A link's name is its page's title, and its text the address again.
            fileType = nil
        } else {
            fileType = file
        }
        guard hasFileURL || isText || isLink || fileType != nil else { return nil }
    }

    /// Mirrors Ghostty's `Shell.escape` (internal in the library). By scalar: a combining mark after a space or a `;`
    /// makes one `Character` of both, and the shell still reads the first.
    static func shellEscaped(_ path: String) -> String {
        let sensitive = "\\ ()[]{}<>\"'`!#$&;|*?\t".unicodeScalars
        var result = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            if sensitive.contains(scalar) {
                result.append("\\")
            }
            result.append(scalar)
        }
        return String(result)
    }
}
