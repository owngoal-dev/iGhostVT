//
//  UIWindow+Keyboard.swift
//  iGhostVT
//

import UIKit

extension UIWindow {
    /// Whether typing goes to this window. On the Mac each scene has a key window of its own, so UIKit's answer is
    /// true in several at once; AppKit names the one.
    var hasKeyboard: Bool {
        #if targetEnvironment(macCatalyst)
            isKeyWindow && windowScene.map(CatalystWindowChrome.isKey) ?? false
        #else
            isKeyWindow
        #endif
    }
}
