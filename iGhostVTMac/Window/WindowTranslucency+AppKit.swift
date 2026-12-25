//
//  WindowTranslucency+AppKit.swift
//  iGhostVT
//

import AppKit

extension WindowTranslucency {
    /// Call once the window has a number, which it gets with its first place on the screen.
    @MainActor
    static func apply(to window: NSWindow) {
        guard isEnabled else { return }
        window.isOpaque = false
        // Nothing at all would let clicks through to what is behind.
        window.backgroundColor = .white.withAlphaComponent(0.001)
        setBlur(blurRadius, on: window)
        window.invalidateShadow()
    }

    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetBlurRadius = @convention(c) (Int32, Int, Int) -> Int32

    @MainActor
    private static func setBlur(_ radius: Int, on window: NSWindow) {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        let number = window.windowNumber
        guard number > 0,
              let connectionSymbol = dlsym(handle, "CGSDefaultConnectionForThread"),
              let blurSymbol = dlsym(handle, "CGSSetWindowBackgroundBlurRadius")
        else {
            AppLog.warning(.app, "window blur unavailable")
            return
        }
        let connection = unsafeBitCast(connectionSymbol, to: DefaultConnection.self)()
        let status = unsafeBitCast(blurSymbol, to: SetBlurRadius.self)(connection, number, radius)
        if status != 0 {
            AppLog.warning(.app, "window \(number) blur radius \(radius) refused, status \(status)")
        }
    }
}
