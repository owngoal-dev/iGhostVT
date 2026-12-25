//
//  WindowOrder.swift
//  iGhostVT
//

#if os(macOS) || targetEnvironment(macCatalyst)
    enum WindowOrder {
        /// Whether the person is typing in `window`, or in a sheet or a popover of the same window. `keyWindow` is the
        /// app's, and there is none while another app is in front.
        static func isInFront<Window: AnyObject>(
            _ window: Window,
            keyWindow: Window?,
            windowBelow: (Window) -> Window?,
        ) -> Bool {
            func bottom(_ window: Window) -> Window {
                var bottom = window
                while let below = windowBelow(bottom) {
                    bottom = below
                }
                return bottom
            }
            return keyWindow.map { bottom($0) === bottom(window) } ?? false
        }

        /// Whether `window` is `host`, or a sheet or a popover over it, however deep.
        static func isPart<Window: AnyObject>(
            _ window: Window,
            of host: Window,
            windowBelow: @escaping (Window) -> Window?,
        ) -> Bool {
            sequence(first: window, next: windowBelow).contains { $0 === host }
        }
    }
#endif
