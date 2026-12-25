//
//  SystemAlertKeys.swift
//  iGhostVT
//

import UIKit

#if targetEnvironment(macCatalyst)
    /// The keys of a window while it has an alert, which AppKit shows as a sheet of its own, of the window or of a page
    /// over it. Those typed once that is answered are kept until the window has the keyboard again.
    @MainActor
    final class SystemAlertKeys {
        private weak var alert: SystemAlert?
        private weak var window: UIWindow?
        private weak var host: NSObject?
        private weak var sheet: NSObject?
        private var shownAt = TimeInterval.infinity
        private var expiresAt = TimeInterval.zero
        private var monitor: CatalystEventMonitor?
        /// As they came: UIKit throws at a key that does not come from the system.
        private var held: [NSObject] = []

        private var now: TimeInterval {
            ProcessInfo.processInfo.systemUptime
        }

        init(of alert: SystemAlert, in window: UIWindow, host: NSObject) {
            self.alert = alert
            self.window = window
            self.host = host
            monitor = CatalystEventMonitor(.keyDown, .keyUp) { [weak self] event in
                self?.passes(event) ?? true
            }
        }

        func didShow(_ sheet: NSObject) {
            self.sheet = sheet
            shownAt = now
        }

        /// AppKit has taken the sheet away.
        var isSheetGone: Bool {
            shownAt < .infinity && sheet?.windowBelow == nil
        }

        /// Typed late, a Return could run a command nobody expects any more. AppKit takes 0.3 s of the 1.5 there are.
        func willLeave() {
            expiresAt = now + 1.2
        }

        /// The alert is gone. Whoever takes the keyboard now, the next tab's terminal perhaps, may be a moment late, so
        /// nothing is to change for two looks in a row.
        func handOver(looks: Int = 0, last: UIView? = nil) {
            guard let window, let host, !SystemAlert.isShowing(in: window), now < expiresAt else {
                monitor = nil
                return
            }
            let reader = window.firstResponderView
            guard looks < 2 || reader !== last else {
                monitor = nil
                let pages = sequence(first: host) { $0.value(forKey: "attachedSheet") as? NSObject }
                let front = pages.reversed().first { $0 !== sheet } ?? host
                return held.forEach { $0.sendKey(to: front) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
                handOver(looks: reader === last ? looks + 1 : 1, last: reader)
            }
        }

        private func passes(_ event: NSObject) -> Bool {
            guard event.isKeyDown else {
                guard held.last(where: { $0.keyCode == event.keyCode })?.isKeyDown == true else { return true }
                held.append(event)
                return false
            }
            let key = AlertKey(
                keyCode: event.keyCode,
                modifiers: event.keyModifiers,
                isRepeat: event.value(forKey: "isARepeat") as? Bool ?? false,
                target: target(of: event)
            )
            switch key {
            case .passes: return true
            case .isDropped: break
            case .isHeld: held.append(event)
            case .pressesDefault: alert?.pressDefault()
            }
            return false
        }

        private func target(of event: NSObject) -> AlertKey.Target {
            guard let window = event.value(forKey: "window") as? NSObject, let host else { return .otherWindow }
            // What is typed while AppKit is busy taking the sheet away comes later, and is still the sheet's.
            guard window === sheet || WindowOrder.isPart(window, of: host, windowBelow: \.windowBelow) else {
                return .otherWindow
            }
            let stamp = event.value(forKey: "timestamp") as? TimeInterval ?? 0
            guard AlertReading.pressTime(stamp, now: now, shownAt: shownAt) >= shownAt else { return .windowBefore }
            // A click answers before it can have been read, too.
            guard let alert, !alert.isLeaving, sheet?.windowBelow != nil else { return .windowAfter }
            let isRead = AlertReading.isOver(for: stamp, now: now, shownAt: shownAt, isUnasked: alert.isUnasked)
            return window === sheet && isRead ? .alert : .windowBefore
        }
    }

    extension NSObject {
        /// The one a sheet or a popover of AppKit's belongs to.
        var windowBelow: NSObject? {
            (value(forKey: "sheetParent") ?? value(forKey: "parentWindow")) as? NSObject
        }

        fileprivate var isKeyDown: Bool {
            value(forKey: "type") as? UInt64 == CatalystEventMonitor.EventType.keyDown.rawValue
        }

        fileprivate var keyCode: Int {
            value(forKey: "keyCode") as? Int ?? 0
        }

        fileprivate var keyModifiers: KeyChord.Modifiers {
            KeyChord.Modifiers(rawValue: value(forKey: "modifierFlags") as? Int ?? 0).intersection(.all)
        }

        /// As `NSApplication` does for a key of `window`, which this one need not name: the menus' shortcuts first.
        @MainActor
        fileprivate func sendKey(to window: NSObject) {
            if isKeyDown, keyModifiers.contains(.command) {
                typealias Perform = @convention(c) (NSObject, Selector, NSObject) -> Bool
                let selector = NSSelectorFromString("performKeyEquivalent:")
                let menu = CatalystWindowChrome.nsApplication?.value(forKey: "mainMenu") as? NSObject
                let isShortcut = [window, menu].compactMap(\.self).contains {
                    unsafeBitCast($0.method(for: selector), to: Perform.self)($0, selector, self)
                }
                guard !isShortcut else { return }
            }
            _ = window.perform(NSSelectorFromString("sendEvent:"), with: self)
        }
    }
#endif
