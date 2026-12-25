//
//  CatalystEventMonitor.swift
//  iGhostVT
//

import Foundation

#if targetEnvironment(macCatalyst)
    /// `NSEvent`'s local monitor: hears of the app's own events before their window does, for as long as it is kept.
    final class CatalystEventMonitor {
        enum EventType: UInt64 {
            case keyDown = 10
            case keyUp = 11
            case otherMouseDown = 25
            case otherMouseUp = 26
        }

        private let monitor: AnyObject

        /// `handler` answers whether the event goes on to its window.
        init?(_ types: EventType..., handler: @escaping @MainActor (NSObject) -> Bool) {
            let selector = NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")
            guard let eventClass = NSClassFromString("NSEvent"),
                  let method = class_getClassMethod(eventClass, selector)
            else { return nil }
            typealias Handler = @convention(block) (NSObject) -> NSObject?
            typealias AddMonitor = @convention(c) (AnyClass, Selector, UInt64, Handler) -> AnyObject?
            let block: Handler = { event in
                nonisolated(unsafe) let event = event
                return MainActor.assumeIsolated { handler(event) } ? event : nil
            }
            let mask = types.reduce(UInt64(0)) { $0 | 1 << $1.rawValue }
            guard let monitor = unsafeBitCast(method_getImplementation(method), to: AddMonitor.self)(
                eventClass,
                selector,
                mask,
                block,
            ) else { return nil }
            self.monitor = monitor
        }

        deinit {
            _ = (NSClassFromString("NSEvent") as? NSObject.Type)?
                .perform(NSSelectorFromString("removeMonitor:"), with: monitor)
        }
    }
#endif
