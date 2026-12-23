/// The macOS SDK has no UIKit; TerminalSessionStore keeps the screen on with it.
@MainActor
public final class UIApplication {
    public static let shared = UIApplication()
    public var isIdleTimerDisabled = false
}
