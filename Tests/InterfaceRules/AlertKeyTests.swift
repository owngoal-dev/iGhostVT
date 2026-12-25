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
        check(key(code, in: .windowBefore), .isDropped, "\(name) before the alert was up is no answer, nor for later")
        check(key(code, .shift), .passes, "\(name) with a modifier is not an answer")
    }
    check(key(escape), .passes, "Escape is left to the alert")
    check(key(escape, held: true), .isDropped, "Escape held since before the alert answers nothing")
    check(key(escape, in: .windowBefore), .isDropped, "nor is Escape")
    check(key(period, .command), .passes, "Command-Period is left to the alert")
    check(key(period, .command, held: true), .isDropped, "Command-Period held answers nothing")
    check(key(quit, .command, in: .windowBefore), .passes, "Command-Q does not wait for an answer")
    check(key(letter), .passes, "a letter is left to the alert")
    check(key(letter, in: .windowBefore), .isDropped, "a letter before the alert was up does not wait for the answer")
    check(key(letter, in: .windowAfter), .isHeld, "a letter after the answer is kept for the terminal")
    check(key(letter, .control, in: .windowAfter), .isHeld, "so is one with Control")
    check(key(letter, held: true, in: .windowAfter), .isDropped, "but no repeats")
    check(key(returnKey, in: .windowAfter), .isHeld, "Return once more is for the terminal")
    check(key(letter, .command, in: .windowAfter), .isHeld, "a shortcut keeps its place among what is typed")
    check(key(returnKey, in: .otherWindow), .passes, "another window keeps its Return")
    check(key(returnKey, held: true, in: .otherWindow), .passes, "and may have it held")
}
