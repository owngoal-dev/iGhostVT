/// Times as an iPad sent them with Command-W held for two seconds.
func heldCommandTests() {
    var held = HeldCommand()
    held.keyWentDown()
    check([10, 10.4, 10.5, 10.6, 10.7].map { held.isRepeat(at: $0) }, [false, true, true, true, true], "held keys count once")
    held.keyWentDown()
    check(held.isRepeat(at: 10.8), false, "pressed anew they count again at once")
    check(held.isRepeat(at: 14), false, "a click in the menu counts without a key")
}
