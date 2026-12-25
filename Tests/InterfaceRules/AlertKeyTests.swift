/// Keys that go down on the Mac while an alert is up. Before the rule, AppKit answered the alert by itself.
func alertKeyTests() {
    print("interface-rules: keys under an alert")
    let returnKey = 36
    let enter = 76
    let escape = 53
    let period = 47
    let letter = 0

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
        check(key(code, in: .windowBelow), .isDropped, "\(name) before the alert has the keyboard answers nothing")
        check(key(code, .shift), .passes, "\(name) with a modifier is not an answer")
    }
    check(key(escape), .passes, "Escape is left to the alert")
    check(key(escape, held: true), .isDropped, "Escape held since before the alert answers nothing")
    check(key(period, .command), .passes, "Command-Period is left to the alert")
    check(key(period, .command, held: true), .isDropped, "Command-Period held answers nothing")
    check(key(letter), .passes, "a letter is left to the alert")
    check(key(letter, in: .windowBelow), .isDropped, "nothing is typed below an alert that comes or goes")
    check(key(returnKey, in: .otherWindow), .passes, "another window keeps its Return")
    check(key(returnKey, held: true, in: .otherWindow), .passes, "and may have it held")
}
