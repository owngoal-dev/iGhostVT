//
//  SystemAlert.swift
//  iGhostVT
//

import Combine
import UIKit

/// One system alert, over whatever its window shows. A window has one at a time, and it has the keyboard to itself.
final class SystemAlert: UIAlertController {
    /// Posted once it is off screen and what was answered has run.
    static let didDisappear = Notification.Name("\(AppEdition.identifierPrefix).alertDidDisappear")

    /// Runs if it goes without a button having been pressed: its page or its window closed, or another alert took its
    /// place. The cancel button's action unless set.
    var onDismissUnanswered: (() -> Void)?

    private var defaultAction: AlertAction?
    private var cancelAction: AlertAction?
    private var hasAnswered = false
    private var refusals = 0

    /// Those on their way into a window that is still clearing what was there. Often nobody else holds them, and a
    /// prompt that took the moment between two alerts for a free window would take the second one down.
    private static var waiting: [SystemAlert: UIWindow] = [:]

    convenience init(title: String.LocalizationValue, message: String.LocalizationValue, actions: [AlertAction]) {
        self.init(verbatim: String(localized: title), message: String(localized: message), actions: actions)
    }

    convenience init(verbatim title: String, message: String = "", actions: [AlertAction]) {
        self.init(title: title, message: message, preferredStyle: .alert)
        defaultAction = actions.defaultAction
        cancelAction = actions.first { $0.role == .cancel }
        onDismissUnanswered = cancelAction?.handler
        for action in actions {
            let button = UIAlertAction(title: action.title, style: action.role.style) { [weak self] _ in
                #if targetEnvironment(macCatalyst)
                    // A Return answers while the alert is still coming up, and it stays for a click until it is there.
                    guard self?.hasAnswered != true else { return }
                #endif
                self?.hasAnswered = true
                action.handler()
            }
            addAction(button)
            if action.id == defaultAction?.id {
                preferredAction = button
            }
        }
    }

    // MARK: - Showing

    /// Counts one that is about to be shown, and one whose answer has yet to run.
    static func isShowing(in window: UIWindow) -> Bool {
        guard !waiting.values.contains(window) else { return true }
        var controller = window.rootViewController?.presentedViewController
        while let current = controller {
            if current is SystemAlert {
                return true
            }
            controller = current.presentedViewController
        }
        return false
    }

    /// Goes on the frontmost page once nothing there is moving: UIKit drops an alert presented meanwhile. On the Mac it
    /// also waits for its window to be in front.
    func present(in window: UIWindow?) {
        // A try can be taken late. The next one would find this very alert in front, and dismiss it to make room.
        guard !hasAnswered, presentingViewController == nil, let window, let root = window.rootViewController else {
            Self.waiting[self] = nil
            return
        }
        #if targetEnvironment(macCatalyst)
            takePlace(in: window)
        #else
            Self.waiting[self] = window
        #endif
        var presenter = root
        while let presented = presenter.presentedViewController {
            if presented.isBeingPresented || presented.isBeingDismissed, let coordinator = presented.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.present(in: window)
                }
                return
            }
            guard !presented.isBeingDismissed else { break }
            guard !(presented is SystemAlert) else {
                presented.dismiss(animated: true) { [weak self] in
                    self?.present(in: window)
                }
                return
            }
            presenter = presented
        }
        #if targetEnvironment(macCatalyst)
            guard !mustWait(for: window) else { return }
        #endif
        presenter.present(self, animated: true)
        guard presentingViewController == nil else {
            Self.waiting[self] = nil
            #if targetEnvironment(macCatalyst)
                watchKeys(in: window)
            #endif
            return
        }
        // UIKit refuses without a word: a menu still closing, a window that has yet to come up.
        refusals += 1
        guard refusals < 20 else {
            AppLog.warning(.app, "an alert was not presented: the window stayed busy")
            Self.waiting[self] = nil
            return leave()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.present(in: window)
        }
    }

    /// Takes it down without running an action. `completion` runs once it is gone.
    func close(then completion: (() -> Void)? = nil) {
        hasAnswered = true
        // UIKit drops a dismissal while it is still coming up.
        if isBeingPresented || isBeingDismissed, let coordinator = transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                self?.close(then: completion)
            }
        } else if presentingViewController != nil, !isBeingDismissed {
            dismiss(animated: true, completion: completion)
        } else {
            Self.waiting[self] = nil
            leave()
            completion?()
        }
    }

    // MARK: - The Mac's Window

    #if targetEnvironment(macCatalyst)
        private var windowChanges: Set<AnyCancellable> = []

        /// Of those that wait for a window the newest is left, as it would be on screen.
        private func takePlace(in window: UIWindow) {
            guard Self.waiting.updateValue(window, forKey: self) == nil else { return }
            for (alert, itsWindow) in Self.waiting where itsWindow === window && alert !== self {
                alert.leaveUnanswered()
            }
        }

        /// For a sheet AppKit brings its window ahead of every other, out of the Dock too, and gives it the keyboard.
        private func mustWait(for window: UIWindow) -> Bool {
            guard let scene = window.windowScene, let host = CatalystWindowChrome.hostWindow(for: scene) else {
                // At launch AppKit's window comes later than UIKit's.
                guard refusals < 20 else { return false }
                refusals += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak window] in
                    self?.present(in: window)
                }
                return true
            }
            if windowChanges.isEmpty {
                observe(host, of: window, in: scene)
            }
            let keyWindow = CatalystWindowChrome.nsApplication?.value(forKey: "keyWindow") as? NSObject
            let isInFront = WindowOrder.isInFront(host, keyWindow: keyWindow) { window in
                (window.value(forKey: "sheetParent") ?? window.value(forKey: "parentWindow")) as? NSObject
            }
            return !isInFront
        }

        private func observe(_ host: NSObject, of window: UIWindow, in scene: UIWindowScene) {
            let center = NotificationCenter.default
            center.publisher(for: Notification.Name("NSWindowDidBecomeKeyNotification"))
                // AppKit is not done with the window yet.
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak window] _ in
                    guard let self, Self.waiting[self] != nil else { return }
                    present(in: window)
                }
                .store(in: &windowChanges)
            center.publisher(for: Notification.Name("NSWindowWillBeginSheetNotification"), object: host)
                // The window has it a turn later.
                .receive(on: DispatchQueue.main)
                .sink { [weak host] _ in
                    // Or the app could not be quit meanwhile, nor the Mac shut down.
                    (host?.value(forKey: "attachedSheet") as? NSObject)?
                        .setValue(false, forKey: "preventsApplicationTerminationWhenModal")
                }
                .store(in: &windowChanges)
            center.publisher(for: UIScene.didDisconnectNotification, object: scene)
                .merge(
                    with: center.publisher(for: Notification.Name("NSWindowWillCloseNotification"), object: host),
                    center.publisher(for: Notification.Name("NSApplicationWillTerminateNotification")),
                )
                .sink { [weak self] _ in self?.leaveUnanswered() }
                .store(in: &windowChanges)
        }

        private func leaveUnanswered() {
            Self.waiting[self] = nil
            leave()
        }
    #endif

    // MARK: - Keyboard

    /// Who had the keyboard. A terminal lets go of it before this is presented (`FocusCoordinator.alertWillAppear`).
    private weak var interrupted: UIView?

    /// Where there is a focus system, as with a hardware keyboard on iOS 27, UIKit's own leaves the keyboard to whoever
    /// had it, and all that is typed would go on to the terminal behind.
    override var canBecomeFirstResponder: Bool {
        true
    }

    override func viewWillAppear(_ animated: Bool) {
        interrupted = presentingViewController?.view.window?.firstResponderView
        super.viewWillAppear(animated)
        becomeFirstResponder()
    }

    /// None, UIKit's own included: it repeats a command while its key is held, and one held since before the alert came
    /// up must not answer it.
    override var keyCommands: [UIKeyCommand]? {
        nil
    }

    /// Runs once for a key, as it goes down. No key goes on from here: UIKit would repeat what is typed, and the terminal
    /// would get the rest once the alert is gone.
    override func pressesBegan(_ presses: Set<UIPress>, with _: UIPressesEvent?) {
        for key in presses.compactMap(\.key) {
            let modifiers = key.modifierFlags.subtracting([.numericPad, .alphaShift])
            switch key.keyCode {
            case .keyboardReturnOrEnter, .keypadEnter:
                if modifiers.isEmpty { press(defaultAction) }
            case .keyboardEscape:
                if modifiers.isEmpty { press(cancelAction) }
            default:
                // Command-Period arrives as Escape, without Command, except on a layout that needs Shift for a period.
                if modifiers.isEmpty && key.charactersIgnoringModifiers == UIKeyCommand.inputEscape
                    || modifiers.subtracting(.shift) == .command && key.characters == "."
                {
                    press(cancelAction)
                }
            }
        }
    }

    override func pressesChanged(_: Set<UIPress>, with _: UIPressesEvent?) {}
    override func pressesEnded(_: Set<UIPress>, with _: UIPressesEvent?) {}
    override func pressesCancelled(_: Set<UIPress>, with _: UIPressesEvent?) {}

    private func press(_ action: AlertAction?) {
        guard let action, !hasAnswered, !isBeingDismissed else { return }
        close(then: action.handler)
    }

    #if targetEnvironment(macCatalyst)
        private var keyMonitor: CatalystEventMonitor?

        /// AppKit shows this one as a sheet of its own and takes its keys: none of the above hears of them.
        private func watchKeys(in window: UIWindow) {
            guard let scene = window.windowScene, let host = CatalystWindowChrome.hostWindow(for: scene) else { return }
            keyMonitor = CatalystEventMonitor(.keyDown) { [weak self, weak host] event in
                guard let self, let host else { return true }
                let key = AlertKey(
                    keyCode: event.value(forKey: "keyCode") as? Int ?? 0,
                    modifiers: KeyChord.Modifiers(rawValue: event.value(forKey: "modifierFlags") as? Int ?? 0)
                        .intersection(.all),
                    isRepeat: event.value(forKey: "isARepeat") as? Bool ?? false,
                    target: target(of: event, in: host)
                )
                if key == .pressesDefault {
                    press(defaultAction)
                }
                return key == .passes
            }
        }

        private func target(of event: NSObject, in host: NSObject) -> AlertKey.Target {
            guard let window = event.value(forKey: "window") as? NSObject else { return .otherWindow }
            if window.value(forKey: "sheetParent") as? NSObject === host {
                return hasAnswered ? .windowBelow : .alert
            }
            return window === host ? .windowBelow : .otherWindow
        }
    #endif

    /// Unless the answer gave it to somebody, or another alert is up.
    private func returnKeyboard() {
        guard let interrupted, let window = interrupted.window, window.firstResponderView == nil,
              !Self.isShowing(in: window)
        else { return }
        interrupted.becomeFirstResponder()
    }

    // MARK: - Leaving

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || presentingViewController == nil else { return }
        // UIKit runs the pressed button's action right after this.
        DispatchQueue.main.async { self.leave() }
    }

    private func leave() {
        #if targetEnvironment(macCatalyst)
            keyMonitor = nil
            windowChanges = []
        #endif
        if !hasAnswered {
            hasAnswered = true
            onDismissUnanswered?()
        }
        returnKeyboard()
        NotificationCenter.default.post(name: Self.didDisappear, object: self)
    }
}

extension AlertAction.Role {
    fileprivate var style: UIAlertAction.Style {
        switch self {
        case .normal: .default
        case .cancel: .cancel
        case .destructive: .destructive
        }
    }
}
