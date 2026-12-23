import Foundation

enum TitleGlyphs {
    /// Asks for the text form of symbols that have both forms and name neither, `✳` being the common one: the
    /// system font draws those as emoji, where the terminal draws text.
    static func asText(_ title: String) -> String {
        let scalars = title.unicodeScalars
        guard scalars.contains(where: isAmbiguous) else { return title }
        var result = String.UnicodeScalarView()
        for index in scalars.indices {
            result.append(scalars[index])
            guard isAmbiguous(scalars[index]) else { continue }
            let next = scalars.index(after: index)
            if next == scalars.endIndex || !choosesForm(scalars[next]) {
                result.append("\u{FE0E}")
            }
        }
        return String(result)
    }

    private static func isAmbiguous(_ scalar: Unicode.Scalar) -> Bool {
        !scalar.isASCII && scalar.properties.isEmoji && !scalar.properties.isEmojiPresentation
    }

    /// A variation selector, a skin tone or a joiner after the symbol already settles how it is drawn.
    private static func choosesForm(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isVariationSelector || scalar.properties.isEmojiModifier || scalar.value == 0x200D
    }
}
