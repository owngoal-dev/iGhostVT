/// Whether an alert may come up in a window on the Mac: AppKit would bring the window forward for it.
func windowOrderTests() {
    print("interface-rules: the window in front")

    final class Window {
        let below: Window?

        init(on below: Window? = nil) {
            self.below = below
        }
    }

    let terminal = Window(), settings = Window()
    let page = Window(on: terminal), alertOnPage = Window(on: page)

    func isInFront(_ window: Window, keyWindow: Window?) -> Bool {
        WindowOrder.isInFront(window, keyWindow: keyWindow, windowBelow: \.below)
    }

    check(isInFront(terminal, keyWindow: terminal), true, "the window the person types in")
    check(isInFront(terminal, keyWindow: settings), false, "Settings in front: the terminal waits")
    check(isInFront(terminal, keyWindow: nil), false, "another app in front: every window waits")
    check(isInFront(terminal, keyWindow: alertOnPage), true, "a sheet of the window, however deep")
    check(isInFront(page, keyWindow: terminal), true, "a page of the window in front")
    check(isInFront(settings, keyWindow: alertOnPage), false, "a sheet of another window")
}
