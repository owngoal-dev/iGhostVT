//
//  SystemAlertKeys.swift
//  iGhostVT
//

import UIKit

#if targetEnvironment(macCatalyst)
    /// The keys of a window while it has an alert. AppKit shows that as a sheet of its own and takes its keys. What is
    /// typed for the window as the sheet comes and goes is kept, and handed over once the alert is gone.
    @MainActor
    final class SystemAlertKeys {
        private struct Held {
            /// As it came: UIKit throws at a key that does not come from the system.
            let event: NSObject
            weak var host: NSObject?
            let isFromBefore: Bool
            /// Who had the keyboard before the alert.
            weak var reader: UIView?
        }

        /// In order. An alert that follows another hands over the keys of both.
        private static var held: [Held] = []

        private weak var alert: SystemAlert?
        private weak var window: UIWindow?
        private weak var host: NSObject?
        private var monitor: CatalystEventMonitor?

        /// The alert as AppKit has it, once it is up.
        private weak var sheet: NSObject?
        private var shownAt = TimeInterval.infinity

        init(of alert: SystemAlert, in window: UIWindow, host: NSObject) {
            self.alert = alert
            self.window = window
            self.host = host
            monitor = CatalystEventMonitor(.keyDown, .keyUp) { [weak self] event in
                self?.passes(event) ?? true
            }
        }

        func didShow(_ sheet: NSObject?) {
            self.sheet = sheet
            shownAt = ProcessInfo.processInfo.systemUptime
        }

        private func passes(_ event: NSObject) -> Bool {
            guard let host else { return true }
            let keyCode = event.keyCode
            guard event.isKeyDown else {
                let isDownHeld = Self.held.last { $0.host === host && $0.event.keyCode == keyCode }?.event.isKeyDown == true
                if isDownHeld {
                    hold(event)
                }
                return !isDownHeld
            }
            let key = AlertKey(
                keyCode: keyCode,
                modifiers: event.keyModifiers,
                isRepeat: event.value(forKey: "isARepeat") as? Bool ?? false,
                target: target(of: event, in: host)
            )
            switch key {
            case .passes: return true
            case .isDropped: break
            case .isHeld: hold(event)
            case .pressesDefault: alert?.pressDefault()
            }
            return false
        }

        private func target(of event: NSObject, in host: NSObject) -> AlertKey.Target {
            guard let window = event.value(forKey: "window") as? NSObject else { return .otherWindow }
            let isOnHost = window.value(forKey: "sheetParent") as? NSObject === host
            // AppKit is busy while it takes the sheet away. What is typed meanwhile comes later, and is still the sheet's.
            guard isOnHost || window === sheet || window === host else { return .otherWindow }
            guard !isFromBefore(event) else { return .windowBefore }
            return isOnHost && alert?.isLeaving == false ? .alert : .windowAfter
        }

        /// Whoever pressed it had yet to see the alert, even if AppKit has given it to that since. Only asked at first:
        /// the time of a key from another program may be anything.
        private func isFromBefore(_ event: NSObject) -> Bool {
            let pressedAt = event.value(forKey: "timestamp") as? TimeInterval ?? 0
            return pressedAt < shownAt && ProcessInfo.processInfo.systemUptime < shownAt + 1
        }

        private func hold(_ event: NSObject) {
            Self.held.append(Held(
                event: event,
                host: host,
                isFromBefore: isFromBefore(event),
                reader: alert?.interrupted ?? window?.firstResponderView
            ))
        }

        // MARK: - Handing Over

        /// The alert is gone. Whoever takes the keyboard now, a terminal as before or the one of the next tab, may be a
        /// moment late, so it is to have it for two looks in a row. New keys queue up behind the others until then.
        func end(isExpectingReader: Bool) {
            guard let window, !SystemAlert.isShowing(in: window) else {
                monitor = nil
                return
            }
            guard isExpectingReader else { return handOver() }
            look(after: window.firstResponderView, times: 0, left: 20)
        }

        private func look(after last: UIView?, times: Int, left: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
                let reader = window?.firstResponderView
                let times = reader != nil && reader === last ? times + 1 : 0
                if times == 2 || left == 0 {
                    handOver()
                } else {
                    look(after: reader, times: times, left: left - 1)
                }
            }
        }

        /// The window goes too.
        func discard() {
            monitor = nil
            Self.held.removeAll { $0.host === host }
        }

        private func handOver() {
            monitor = nil
            guard let host else { return }
            let keys = Self.held.filter { $0.host === host }
            Self.held.removeAll { $0.host === host }
            for key in keys {
                // One typed before the alert is not for another tab.
                guard !key.isFromBefore || key.reader != nil && key.reader === window?.firstResponderView else { continue }
                key.event.sendKey(to: host)
            }
        }
    }

    extension NSObject {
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
            if isKeyDown, !keyModifiers.isDisjoint(with: [.command, .control]) {
                typealias Perform = @convention(c) (NSObject, Selector, NSObject) -> Bool
                let selector = NSSelectorFromString("performKeyEquivalent:")
                let menu = CatalystWindowChrome.nsApplication?.value(forKey: "mainMenu") as? NSObject
                for target in [window, menu].compactMap(\.self)
                    where unsafeBitCast(target.method(for: selector), to: Perform.self)(target, selector, self)
                {
                    return
                }
            }
            _ = window.perform(NSSelectorFromString("sendEvent:"), with: self)
        }
    }
#endif
