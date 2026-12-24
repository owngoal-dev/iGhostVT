import Combine
import SwiftUI
import UIKit

/// Tracks software keyboard visibility and window overlap above the bottom safe area.
/// Excludes hardware-keyboard accessory bars from `isVisible` so compact bottom controls stay reachable.
@MainActor
final class KeyboardState: ObservableObject {
    @Published private(set) var isVisible = false
    @Published private(set) var overlap: CGFloat = 0
    /// True when `overlap` reflects only an accessory bar that is not announced as docked:
    /// that of a floating/split keyboard, or one iOS 27 does not announce.
    @Published private(set) var isUndocked = false

    var showsAccessoryBarOnly: Bool {
        !isVisible && overlap > 0
    }

    /// Re-measures the last announced frame when the window attaches after an early launch keyboard notification.
    weak var window: UIWindow? {
        didSet {
            guard window !== oldValue, let lastScreenFrame else { return }
            (isVisible, overlap, isUndocked) = measure(lastScreenFrame, isSettled: true)
        }
    }

    private var lastScreenFrame: CGRect?
    private var announcedOwnBar = false
    /// True while `overlap` comes from the bar itself because no announcement placed it.
    private var holdsUnannouncedBar = false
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
                    .sink { [weak self] _ in
                        MainActor.assumeIsolated { self?.keyBarMoved() }
                    }
                    .store(in: &cancellables)
            }
        #endif
    }

    private func keyboardFrameChanged(_ notification: Notification, isSettled: Bool) {
        let info = notification.userInfo
        guard let screenFrame = info?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        lastScreenFrame = screenFrame
        let (visible, announcedOverlap, announcedUndocked) = measure(screenFrame, isSettled: isSettled)
        let placesNothing = !visible && announcedOverlap == 0 && (isSettled || holdsUnannouncedBar)
        let overlap = placesNothing ? unannouncedBarOverlap() : announcedOverlap
        holdsUnannouncedBar = placesNothing && overlap > 0
        let undocked = announcedUndocked || holdsUnannouncedBar
        guard visible != isVisible || overlap != self.overlap || undocked != isUndocked else { return }
        let duration = info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        withAnimation(Self.keyboardAnimation(duration: duration)) {
            isVisible = visible
            self.overlap = overlap
            isUndocked = undocked
        }
    }

    /// A keyboard dismissed while still coming up keeps announcing the frame it was heading for.
    private func keyboardDidHide() {
        // Every turn of the screen ends in a hide, after which SwiftUI no longer avoids a bar that stayed up.
        if #available(iOS 27.0, *), !isVisible, self.overlap > 0,
           measure(.zero, isSettled: true).overlap >= self.overlap
        {
            holdsUnannouncedBar = true
        }
        guard isVisible || holdsUnannouncedBar else { return }
        lastScreenFrame = .zero
        let (visible, overlap, undocked) = measure(.zero, isSettled: true)
        holdsUnannouncedBar = unannouncedBarOverlap() > 0
        withAnimation(Self.keyboardAnimation(duration: 0.25)) {
            isVisible = visible
            self.overlap = overlap
            isUndocked = undocked
        }
    }

    /// From its second showing on, iOS 27 puts a hardware keyboard's bar up and takes it down unannounced.
    private func keyBarMoved() {
        guard !isVisible else { return }
        // Turning the screen with the bar up announces less than the bar covers, and SwiftUI stops avoiding it.
        if overlap > 0, measure(.zero, isSettled: true).overlap > overlap {
            holdsUnannouncedBar = true
        }
        guard overlap == 0 || holdsUnannouncedBar else { return }
        let measured = unannouncedBarOverlap()
        holdsUnannouncedBar = measured > 0
        guard measured != overlap else { return }
        withAnimation(Self.keyboardAnimation(duration: 0.25)) {
            overlap = measured
            isUndocked = holdsUnannouncedBar
        }
    }

    /// Regular width leaves the bar to SwiftUI, whose own avoidance still hears of it unless the screen turns.
    private func unannouncedBarOverlap() -> CGFloat {
        guard #available(iOS 27.0, *),
              let window, holdsUnannouncedBar || window.traitCollection.horizontalSizeClass == .compact,
              let screen = window.windowScene?.screen,
              let bar = dockedAccessoryBar(under: .zero, isSettled: true, in: window, on: screen)
        else { return 0 }
        return overlap(of: bar, in: window, on: screen)
    }

    private func measure(
        _ screenFrame: CGRect,
        isSettled: Bool,
    ) -> (isVisible: Bool, overlap: CGFloat, isUndocked: Bool) {
        guard let window, let screen = window.windowScene?.screen else { return (false, 0, false) }
        if isDocked(screenFrame, on: screen) {
            guard !ownBarWasTakenDown(screenFrame, isSettled: isSettled, in: window, on: screen) else {
                return (false, 0, false)
            }
            return (
                isSoftwareKeyboard(screenFrame, on: screen),
                overlap(of: includingAccessoryBar(screenFrame, in: window, on: screen), in: window, on: screen),
                false,
            )
        }
        guard let bar = dockedAccessoryBar(under: screenFrame, isSettled: isSettled, in: window, on: screen) else {
            return (false, 0, false)
        }
        return (false, overlap(of: bar, in: window, on: screen), true)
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
            return false
        }
        return announcedOwnBar && bar == nil && !isSoftwareKeyboard(screenFrame, on: screen)
    }

    /// A second window's keyboard can be announced without the accessory bar that stands on it.
    private func includingAccessoryBar(_ screenFrame: CGRect, in window: UIWindow, on screen: UIScreen) -> CGRect {
        guard let bar = accessoryBar(in: window, on: screen), abs(bar.maxY - screenFrame.minY) <= 1
        else { return screenFrame }
        return screenFrame.union(bar)
    }

    // Floating/split keyboards omit their docked accessory bar from the keyboard frame notification.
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
        return bar.maxY >= screen.bounds.maxY - window.safeAreaInsets.bottom - 1 ? bar : nil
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

    /// Matches UIKit's private keyboard spring (curve 7); zero duration disables animation.
    private static func keyboardAnimation(duration: Double) -> Animation? {
        guard duration > 0 else { return nil }
        return .interpolatingSpring(mass: 3, stiffness: 1000, damping: 500, initialVelocity: 0)
    }

    /// Clips against the window's screen (never `UIScreen.main`, which can differ on dual-display phones).
    private func isSoftwareKeyboard(_ screenFrame: CGRect, on screen: UIScreen) -> Bool {
        // Accessory bars stay well under 100 pt; real software keyboards are taller.
        screenFrame.intersection(screen.bounds).height > 100
    }
}

private extension UIView {
    var firstResponderView: UIView? {
        if isFirstResponder { return self }
        for subview in subviews {
            if let found = subview.firstResponderView { return found }
        }
        return nil
    }
}
