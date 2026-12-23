// A title's symbols in a tab's label (iGhostVT/Backend/Session/TitleGlyphs.swift): the ones a terminal draws as text
// stay text, and what the title spelled as an emoji stays one.

func checkTitleGlyphs() {
    print("titles: symbols with a text form and an emoji form")
    let cases: [(title: String, expected: String, description: String)] = [
        ("\u{2733} Claude", "\u{2733}\u{FE0E} Claude", "a symbol that names no form is text"),
        ("\u{2733}", "\u{2733}\u{FE0E}", "also as the whole title"),
        ("\u{2733}\u{FE0F} Claude", "\u{2733}\u{FE0F} Claude", "one asked for as an emoji stays an emoji"),
        ("\u{2733}\u{FE0E} Claude", "\u{2733}\u{FE0E} Claude", "one already text is left alone"),
        ("\u{270C}\u{1F3FD} hi", "\u{270C}\u{1F3FD} hi", "a skin tone keeps its emoji"),
        ("\u{1F469}\u{200D}\u{2764}\u{FE0F}\u{200D}\u{1F469}", "\u{1F469}\u{200D}\u{2764}\u{FE0F}\u{200D}\u{1F469}", "a joined emoji stays whole"),
        ("\u{1F680} build", "\u{1F680} build", "an emoji by default is left alone"),
        ("#1 \u{25D0} 崩溃 1*2", "#1 \u{25D0} 崩溃 1*2", "digits, # and * are plain text"),
    ]
    for item in cases {
        let actual = TitleGlyphs.asText(item.title)
        let isMatch = actual.unicodeScalars.elementsEqual(item.expected.unicodeScalars)
        print("  \(isMatch ? "ok  " : "FAIL") \(item.description)")
        if !isMatch {
            failures.append(item.description)
        }
    }
}
