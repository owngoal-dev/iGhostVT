import Combine
import UIKit

/// Tracks software keyboard visibility and window overlap above the bottom safe area.
/// Excludes hardware-keyboard accessory bars from `isVisible` so compact bottom controls stay reachable.
@MainActor
final class KeyboardState: ObservableObject {
    @Published private(set) var cover = KeyboardCover()

    /// Runs once `cover` holds its new value; whether to move along with the keyboard.
    var onChange: ((_ animated: Bool) -> Void)?

    /// Re-measures the last announced frame when the window attaches after an early launch keyboard notification.
    weak var window: UIWindow? {
        didSet {
            if window !== oldValue {
                remeasure()
            }
        }
    }

    private var lastScreenFrame: CGRect?
    private var announcedOwnBar = false
    private var cancellables: Set<AnyCancellable> = []

    init() {
        for (name, isSettled) in [
            (UIResponder.keyboardWillChangeFrameNotification, false),
            (UIResponder.keyboardDidChangeFrameNotification, true),
        ] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] notification in
                    MainActor.assumeIsolated {
                        self?.keyboardFrameChanged(notification, isSettled: isSettled)
                    }
                }
                .store(in: &cancellables)
        }
        NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.keyboardDidHide() }
            }
            .store(in: &cancellables)
        #if !targetEnvironment(macCatalyst)
            if #available(iOS 27.0, *) {
                NotificationCenter.default.publisher(for: KeyBarWatcher.barDidMove)
                    .sink { [weak self] notification in
                        MainActor.assumeIsolated { self?.keyBarMoved(notification) }
                    }
                    .store(in: &cancellables)
            }
        #endif
    }

    /// Whether a terminal has the software keyboard, or another field a docked one. A floating keyboard is no part of
    /// `cover`, but goes down like any other when its terminal loses the focus.
    var isUp: Bool {
        cover.isVisible
            || LockableTerminalView.softwareKeysOnScreen && window?.firstResponderView is LockableTerminalView
    }

    /// The window moved, was resized, lost a terminal or came back to the front: the keyboard covers another part of it
    /// now.
    func remeasure() {
        // The system turns a window in the background for its snapshots; what it measures then is no use.
        guard window?.windowScene?.activationState != .background else { return }
        guard let lastScreenFrame else {
            if #available(iOS 27.0, *), cover.isUndocked {
                let responder = window?.firstResponderView
                let measured = responder?.inputAccessoryView != nil ? keyBar() : KeyboardCover()
                update(measured, animated: false)
            }
            return
        }
        var measured = measure(lastScreenFrame, isSettled: true)
        if #available(iOS 27.0, *), !measured.isVisible {
            let responder = window?.firstResponderView
            if responder?.inputAccessoryView != nil {
                measured = keyBar()
            } else if responder == nil || cover.overlap == 0 {
                // iOS 27 does not announce that a key bar went: the last frame may still be that of one.
                measured = KeyboardCover()
            }
        }
        update(measured, animated: false)
    }

    private func update(_ measured: KeyboardCover, animated: Bool) {
        guard measured != cover else { return }
        cover = measured
        onChange?(animated)
    }

    private func keyboardFrameChanged(_ notification: Notification, isSettled: Bool) {
        let info = notification.userInfo
        guard let screenFrame = info?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        lastScreenFrame = screenFrame
        var measured = measure(screenFrame, isSettled: isSettled)
        if #available(iOS 27.0, *), !measured.isVisible, window?.firstResponderView?.inputAccessoryView != nil {
            // A bar already up is followed by `keyBarMoved`: a turn of the screen may announce the place it had before.
            guard !cover.isUndocked else { return }
            if measured.overlap == 0, isSettled {
                measured.overlap = measure(.zero, isSettled: true).overlap
            }
            measured.isUndocked = measured.overlap > 0
        }
        let duration = info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        update(measured, animated: duration > 0)
    }

    /// A keyboard dismissed while still coming up keeps announcing the frame it was heading for.
    private func keyboardDidHide() {
        guard cover.isVisible else { return }
        lastScreenFrame = .zero
        update(measure(.zero, isSettled: true), animated: true)
    }

    /// From its second showing on, iOS 27 puts a hardware keyboard's bar up and takes it down unannounced.
    private func keyBarMoved(_ notification: Notification) {
        if let scene = notification.object as? UIWindowScene,
           let ownScene = window?.windowScene,
           scene !== ownScene
        {
            return
        }
        guard window?.windowScene?.activationState != .background else { return }
        let measured = keyBar()
        guard !cover.isVisible, cover.isUndocked || measured.isUndocked else { return }
        update(measured, animated: true)
    }

    private func keyBar() -> KeyboardCover {
        let overlap = measure(.zero, isSettled: true).overlap
        return KeyboardCover(overlap: overlap, isUndocked: overlap > 0)
    }

    private func measure(
        _ screenFrame: CGRect,
        isSettled: Bool,
    ) -> KeyboardCover {
        guard let window, let screen = window.windowScene?.screen else { return KeyboardCover() }
        if isDocked(screenFrame, on: screen) {
            guard !ownBarWasTakenDown(screenFrame, isSettled: isSettled, in: window, on: screen) else {
                return KeyboardCover()
            }
            return KeyboardCover(
                isVisible: isSoftwareKeyboard(screenFrame, on: screen),
                overlap: overlap(of: includingAccessoryBar(screenFrame, in: window, on: screen), in: window, on: screen),
            )
        }
        guard let bar = dockedAccessoryBar(under: screenFrame, isSettled: isSettled, in: window, on: screen) else {
            return KeyboardCover()
        }
        return KeyboardCover(overlap: overlap(of: bar, in: window, on: screen), isUndocked: true)
    }

    private func isDocked(_ screenFrame: CGRect, on screen: UIScreen) -> Bool {
        let onScreen = screenFrame.intersection(screen.bounds)
        return !onScreen.isEmpty && onScreen.maxY >= screen.bounds.maxY - 1
    }

    /// A dismissal first announces this window's bar alone, then takes it down with the focus and announces the same frame.
    private func ownBarWasTakenDown(
        _ screenFrame: CGRect,
        isSettled: Bool,
        in window: UIWindow,
        on screen: UIScreen,
    ) -> Bool {
        let bar = accessoryBar(in: window, on: screen)
        guard isSettled else {
            announcedOwnBar = bar.map { abs($0.minY - screenFrame.minY) <= 1 } ?? false
            // Before iOS 27 that is two heights for one dismissal. The bar has no room of its own on the way down.
            return announcedOwnBar && cover.isVisible && !isSoftwareKeyboard(screenFrame, on: screen)
                && (window.firstResponderView as? LockableTerminalView)?.isLosingFocus == true
        }
        return announcedOwnBar && bar == nil && !isSoftwareKeyboard(screenFrame, on: screen)
    }

    /// A second window's keyboard can be announced without the accessory bar that stands on it.
    private func includingAccessoryBar(_ screenFrame: CGRect, in window: UIWindow, on screen: UIScreen) -> CGRect {
        guard let bar = accessoryBar(in: window, on: screen), abs(bar.maxY - screenFrame.minY) <= 1
        else { return screenFrame }
        return screenFrame.union(bar)
    }

    /// Floating/split keyboards omit their docked accessory bar from the keyboard frame notification.
    private func dockedAccessoryBar(
        under screenFrame: CGRect,
        isSettled: Bool,
        in window: UIWindow,
        on screen: UIScreen,
    ) -> CGRect? {
        let floats = !screenFrame.intersection(screen.bounds).isEmpty
        guard floats || (screenFrame.isEmpty && isSettled),
              let bar = accessoryBar(in: window, on: screen)
        else { return nil }
        var bottom = screen.bounds.maxY
        if #available(iOS 27.0, *) {
            // The bar stands at the bottom of its window, which on iPad may end above the screen's.
            bottom = min(bottom, window.convert(window.bounds, to: screen.coordinateSpace).maxY)
        }
        return bar.maxY >= bottom - window.safeAreaInsets.bottom - 1 ? bar : nil
    }

    private func accessoryBar(in window: UIWindow, on screen: UIScreen) -> CGRect? {
        guard let bar = window.firstResponderView?.inputAccessoryView, bar.window != nil else { return nil }
        return bar.convert(bar.bounds, to: screen.coordinateSpace)
    }

    private func overlap(of screenFrame: CGRect, in window: UIWindow, on screen: UIScreen) -> CGFloat {
        let frame = window.convert(screenFrame, from: screen.coordinateSpace)
        let covered = window.bounds.maxY - frame.minY
        // While the system snapshots a background window rotated, the keyboard lies sideways from its top edge.
        guard frame.width > 0, frame.height > 0, covered > 0, frame.minY > window.bounds.minY else { return 0 }
        return max(0, covered - window.safeAreaInsets.bottom)
    }

    /// Clips against the window's screen (never `UIScreen.main`, which can differ on dual-display phones).
    private func isSoftwareKeyboard(_ screenFrame: CGRect, on screen: UIScreen) -> Bool {
        // Accessory bars stay well under 100 pt; real software keyboards are taller.
        screenFrame.intersection(screen.bounds).height > 100
    }
}

extension UIView {
    var firstResponderView: UIView? {
        if isFirstResponder {
            return self
        }
        for subview in subviews {
            if let found = subview.firstResponderView {
                return found
            }
        }
        return nil
    }
}
