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

    func isPart(_ window: Window, of host: Window) -> Bool {
        WindowOrder.isPart(window, of: host, windowBelow: \.below)
    }

    check(isPart(terminal, of: terminal), true, "a window is its own")
    check(isPart(page, of: terminal), true, "a page over the window")
    check(isPart(alertOnPage, of: terminal), true, "an alert over a page of the window")
    check(isPart(alertOnPage, of: settings), false, "an alert over a page of another window")
    check(isPart(terminal, of: page), false, "a window is no part of its page")
}
