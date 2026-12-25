/// Keys that go down on the Mac while an alert is up. Before the rule, AppKit answered the alert by itself.
func alertKeyTests() {
    print("interface-rules: keys under an alert")
    let returnKey = 36
    let enter = 76
    let escape = 53
    let period = 47
    let letter = 0
    let quit = 12

    func key(
        _ keyCode: Int,
        _ modifiers: KeyChord.Modifiers = [],
        held: Bool = false,
        in target: AlertKey.Target = .alert,
    ) -> AlertKey {
        AlertKey(keyCode: keyCode, modifiers: modifiers, isRepeat: held, target: target)
    }

    for (name, code) in [("Return", returnKey), ("Enter", enter)] {
        check(key(code), .pressesDefault, "\(name) presses the default button, a red one too")
        check(key(code, held: true), .isDropped, "\(name) held since before the alert answers nothing")
        check(key(code, in: .windowBefore), .isHeld, "\(name) for the terminal is no answer to an alert that comes up")
        check(key(code, .shift), .passes, "\(name) with a modifier is not an answer")
    }
    check(key(escape), .passes, "Escape is left to the alert")
    check(key(escape, held: true), .isDropped, "Escape held since before the alert answers nothing")
    check(key(escape, in: .windowBefore), .isHeld, "Escape for the terminal is no answer either")
    check(key(period, .command), .passes, "Command-Period is left to the alert")
    check(key(period, .command, held: true), .isDropped, "Command-Period held answers nothing")
    check(key(quit, .command, in: .windowBefore), .passes, "Command-Q does not wait for an answer")
    check(key(letter), .passes, "a letter is left to the alert")
    for target in [AlertKey.Target.windowBefore, .windowAfter] {
        check(key(letter, in: target), .isHeld, "a letter is kept for the terminal: \(target)")
        check(key(letter, .control, in: target), .isHeld, "so is one with Control: \(target)")
        check(key(letter, held: true, in: target), .isDropped, "but no repeats: \(target)")
    }
    check(key(returnKey, in: .windowAfter), .isHeld, "Return once more is for the terminal")
    check(key(letter, .command, in: .windowAfter), .isHeld, "a shortcut keeps its place among what is typed")
    check(key(returnKey, in: .otherWindow), .passes, "another window keeps its Return")
    check(key(returnKey, held: true, in: .otherWindow), .passes, "and may have it held")
}
