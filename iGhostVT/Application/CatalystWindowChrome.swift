//
//  CatalystWindowChrome.swift
//  iGhostVT
//

import UIKit

#if targetEnvironment(macCatalyst)
    import ObjectiveC

    /// Hooks AppKit scene creation via the ObjC runtime to hide titlebar fills,
    /// center traffic lights on the top bar, and bridge window-level geometry.
    enum CatalystWindowChrome {
        /// iPad-idiom Catalyst scales UIKit coordinates to 77%; Mac idiom is 1:1.
        @MainActor private static let pointsPerScreenPoint: CGFloat =
            UIDevice.current.userInterfaceIdiom == .mac ? 1 : 1 / 0.77

        @MainActor static let titleBarHeight: CGFloat = TabStripBar.height
        private static let windowControlsHeight: CGFloat = 16
        /// `NSWindowStyleMaskFullSizeContentView`; required for `titlebarAppearsTransparent`.
        private static let fullSizeContentViewMask: UInt = 1 << 15
        private static let titlebarSeparatorStyleNone = 1
        /// Right edge of the three 16pt traffic lights (x=8, 7pt gaps → 70 screen pt).
        @MainActor static let windowControlsEnd: CGFloat = 70 * pointsPerScreenPoint

        @MainActor
        static var nsApplication: NSObject? {
            guard let appClass = NSClassFromString("NSApplication") as? NSObject.Type else { return nil }
            return appClass.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue() as? NSObject
        }

        static func install() {
            guard let delegateClass = NSClassFromString("UINSApplicationDelegate") else { return }
            let selector = sel_registerName("didCreateUIScene:transitionContext:")
            guard let method = class_getInstanceMethod(delegateClass, selector) else { return }
            let original = method_getImplementation(method)
            typealias Original = @convention(c) (AnyObject, Selector, UIScene, AnyObject) -> Void
            let block: @convention(block) (AnyObject, UIScene, AnyObject) -> Void = { target, scene, context in
                unsafeBitCast(original, to: Original.self)(target, selector, scene, context)
                MainActor.assumeIsolated {
                    guard !SettingsWindow.isSettings(scene.session),
                          let nsWindow = hostWindow(for: scene)
                    else { return }
                    dress(nsWindow)
                    if opensAlone(scene) {
                        keepFrame(of: nsWindow)
                    }
                    reportKey(of: nsWindow, to: scene)
                    // Visual-effect views may attach after the scene hook; run one extra pass.
                    nonisolated(unsafe) let window = nsWindow
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { dress(window) }
                    }
                    // AppKit re-tiles the titlebar on resize, resetting lights and fills.
                    NotificationCenter.default.addObserver(
                        forName: Notification.Name("NSWindowDidResizeNotification"),
                        object: nsWindow,
                        queue: .main,
                    ) { notification in
                        nonisolated(unsafe) let window = notification.object as? NSObject
                        MainActor.assumeIsolated {
                            guard let window else { return }
                            dress(window)
                        }
                    }
                }
            }
            method_setImplementation(method, imp_implementationWithBlock(block as Any))
        }

        /// UIKit tells a window it became key as its scene connects, not as the person moves between windows.
        @MainActor
        private static func reportKey(of nsWindow: NSObject, to scene: UIScene) {
            NotificationCenter.default.addObserver(
                forName: Notification.Name("NSWindowDidBecomeKeyNotification"),
                object: nsWindow,
                queue: .main,
            ) { [weak scene] _ in
                MainActor.assumeIsolated { (scene?.delegate as? SceneDelegate)?.windowDidBecomeKey() }
            }
            if isKey(nsWindow) {
                (scene.delegate as? SceneDelegate)?.windowDidBecomeKey()
            }
        }

        @MainActor
        static func isKey(_ scene: UIWindowScene) -> Bool {
            hostWindow(for: scene).map(isKey) ?? true
        }

        private static func isKey(_ nsWindow: NSObject) -> Bool {
            nsWindow.value(forKey: "isKeyWindow") as? Bool ?? false
        }

        @MainActor
        private static func hostWindow(for scene: UIScene) -> NSObject? {
            guard let windowScene = scene as? UIWindowScene,
                  let uiWindow = windowScene.windows.first,
                  let app = nsApplication,
                  let delegate = app.perform(NSSelectorFromString("delegate"))?.takeUnretainedValue() as? NSObject
            else { return nil }
            let hostWindow = sel_registerName("hostWindowForUIWindow:")
            guard delegate.responds(to: hostWindow),
                  let proxy = delegate.perform(hostWindow, with: uiWindow)?.takeUnretainedValue() as? NSObject,
                  proxy.responds(to: NSSelectorFromString("attachedWindow")),
                  let nsWindow = proxy.perform(NSSelectorFromString("attachedWindow"))?.takeUnretainedValue() as? NSObject,
                  let windowClass = NSClassFromString("UINSWindow"), nsWindow.isKind(of: windowClass)
            else { return nil }
            return nsWindow
        }

        @MainActor
        private static func nsFrame(of nsWindow: NSObject) -> CGRect? {
            guard let value = nsWindow.value(forKey: "frame") as? NSValue else { return nil }
            var frame = CGRect.zero
            value.getValue(&frame, size: MemoryLayout<CGRect>.size)
            return frame
        }

        @MainActor
        static var pointerLocation: CGPoint? {
            guard let eventClass = NSClassFromString("NSEvent") as? NSObject.Type,
                  let value = eventClass.value(forKey: "mouseLocation") as? NSValue
            else { return nil }
            var point = CGPoint.zero
            value.getValue(&point, size: MemoryLayout<CGPoint>.size)
            return point
        }

        @MainActor
        static func frame(of scene: UIWindowScene) -> CGRect? {
            hostWindow(for: scene).flatMap(nsFrame(of:))
        }

        @MainActor
        static func location(of event: NSObject, in scene: UIWindowScene) -> CGPoint? {
            guard let nsWindow = hostWindow(for: scene),
                  (event.value(forKey: "window") as? NSObject) === nsWindow,
                  let locationValue = event.value(forKey: "locationInWindow") as? NSValue,
                  let frame = nsFrame(of: nsWindow)
            else { return nil }
            var location = CGPoint.zero
            locationValue.getValue(&location, size: MemoryLayout<CGPoint>.size)
            return CGPoint(
                x: location.x * pointsPerScreenPoint,
                y: (frame.height - location.y) * pointsPerScreenPoint,
            )
        }

        @MainActor
        static func barContains(_ point: CGPoint, inWindowFrame frame: CGRect) -> Bool {
            let barHeight = titleBarHeight / pointsPerScreenPoint
            return point.x >= frame.minX && point.x <= frame.maxX
                && point.y <= frame.maxY && point.y >= frame.maxY - barHeight
        }

        @MainActor
        static func placeWindow(of scene: UIWindowScene, topLeft point: CGPoint) {
            guard let nsWindow = hostWindow(for: scene) else { return }
            typealias SetTopLeft = @convention(c) (AnyObject, Selector, CGPoint) -> Void
            let selector = NSSelectorFromString("setFrameTopLeftPoint:")
            guard nsWindow.responds(to: selector) else { return }
            let setTopLeft = unsafeBitCast(nsWindow.method(for: selector), to: SetTopLeft.self)
            setTopLeft(nsWindow, selector, point)
        }

        @MainActor
        static func screenDistance(_ points: CGFloat) -> CGFloat {
            points / pointsPerScreenPoint
        }

        @MainActor
        private static func dress(_ nsWindow: NSObject) {
            clearTitlebarFill(in: nsWindow)
            positionWindowControls(in: nsWindow)
            keepTitlebarBandForContent(nsWindow)
            WindowTranslucency.apply(to: nsWindow)
        }

        private static let savedFrameName = "TerminalWindow"

        @MainActor
        private static func opensAlone(_ scene: UIScene) -> Bool {
            let tabManager = (scene.delegate as? SceneDelegate)?.tabManager
            return ShortcutBridge.tabManagers().allSatisfy { $0 === tabManager }
        }

        @MainActor
        private static func keepFrame(of nsWindow: NSObject) {
            typealias SetFrame = @convention(c) (AnyObject, Selector, NSString) -> Bool
            let restore = NSSelectorFromString("setFrameUsingName:")
            let save = NSSelectorFromString("saveFrameUsingName:")
            guard nsWindow.responds(to: restore), nsWindow.responds(to: save) else { return }
            _ = unsafeBitCast(nsWindow.method(for: restore), to: SetFrame.self)(nsWindow, restore, savedFrameName as NSString)
            for name in ["NSWindowDidResizeNotification", "NSWindowDidMoveNotification"] {
                NotificationCenter.default.addObserver(
                    forName: Notification.Name(name),
                    object: nsWindow,
                    queue: .main,
                ) { notification in
                    _ = (notification.object as? NSObject)?.perform(save, with: savedFrameName)
                }
            }
        }

        /// Keeps `movable = false` so drags in the top-bar band reach tab-strip gestures;
        /// `WindowDragRegion` temporarily enables movement during bare-chrome drags.
        @MainActor
        private static func keepTitlebarBandForContent(_ nsWindow: NSObject) {
            guard nsWindow.responds(to: NSSelectorFromString("setMovable:")) else { return }
            nsWindow.setValue(false, forKey: "movable")
        }

        @MainActor
        private static func clearTitlebarFill(in nsWindow: NSObject) {
            if nsWindow.responds(to: NSSelectorFromString("setTitlebarAppearsTransparent:")) {
                nsWindow.setValue(true, forKey: "titlebarAppearsTransparent")
            }
            if nsWindow.responds(to: NSSelectorFromString("setStyleMask:")),
               let mask = nsWindow.value(forKey: "styleMask") as? NSNumber
            {
                nsWindow.setValue(mask.uintValue | fullSizeContentViewMask, forKey: "styleMask")
            }
            if nsWindow.responds(to: NSSelectorFromString("setTitlebarSeparatorStyle:")) {
                nsWindow.setValue(titlebarSeparatorStyleNone, forKey: "titlebarSeparatorStyle")
            }

            guard let contentView = nsWindow.value(forKey: "contentView") as? NSObject,
                  let themeFrame = contentView.value(forKey: "superview") as? NSObject
            else { return }

            hideDescendants(of: themeFrame, className: "NSTitlebarBackgroundView")
            hideDescendants(of: themeFrame, className: "NSScrollPocket")
            // Keep NSTitlebarContainerView visible because it hosts the traffic lights.
            guard let container = descendants(of: themeFrame, className: "NSTitlebarContainerView").first else {
                return
            }
            hideDescendants(of: container, className: "NSVisualEffectView")
            guard let titlebarView = descendants(of: container, className: "NSTitlebarView").first else {
                return
            }
            titlebarView.setValue(true, forKey: "wantsLayer")
            if let layer = titlebarView.value(forKey: "layer") as? NSObject {
                layer.setValue(UIColor.clear.cgColor, forKey: "backgroundColor")
            }
        }

        @MainActor
        private static func descendants(of root: NSObject, className: String) -> [NSObject] {
            guard let cls = NSClassFromString(className) else { return [] }
            var found: [NSObject] = []
            func walk(_ view: NSObject) {
                if view.isKind(of: cls) {
                    found.append(view)
                }
                guard let subviews = view.value(forKey: "subviews") as? [NSObject] else { return }
                for sub in subviews {
                    walk(sub)
                }
            }
            walk(root)
            return found
        }

        @MainActor
        private static func hideDescendants(of root: NSObject, className: String) {
            for view in descendants(of: root, className: className) {
                view.setValue(true, forKey: "hidden")
            }
        }

        @MainActor
        private static func positionWindowControls(in nsWindow: NSObject) {
            typealias StandardButton = @convention(c) (AnyObject, Selector, Int) -> Unmanaged<AnyObject>?
            typealias SetOrigin = @convention(c) (AnyObject, Selector, CGPoint) -> Void
            let buttonSelector = NSSelectorFromString("standardWindowButton:")
            let originSelector = NSSelectorFromString("setFrameOrigin:")
            guard nsWindow.responds(to: buttonSelector) else { return }
            let standardButton = unsafeBitCast(nsWindow.method(for: buttonSelector), to: StandardButton.self)
            let topInset = (titleBarHeight / 2) / pointsPerScreenPoint - windowControlsHeight / 2
            for kind in 0 ... 2 { // close, miniaturize, zoom
                guard let button = standardButton(nsWindow, buttonSelector, kind)?.takeUnretainedValue() as? NSObject,
                      let frame = (button.value(forKey: "frame") as? NSValue)?.cgRectValue,
                      let superview = button.value(forKey: "superview") as? NSObject,
                      let bounds = (superview.value(forKey: "bounds") as? NSValue)?.cgRectValue
                else { continue }
                let flipped = (superview.value(forKey: "flipped") as? Bool) ?? false
                let y = flipped ? topInset : bounds.height - topInset - frame.height
                let setOrigin = unsafeBitCast(button.method(for: originSelector), to: SetOrigin.self)
                setOrigin(button, originSelector, CGPoint(x: frame.origin.x, y: y))
            }
        }
    }

    extension UIResponder {
        /// Temporarily enables `movable` for this drag; call `endWindowMovement()` when done.
        func dispatchTouchAsWindowMovement() {
            guard let window = currentEventWindow else { return }
            window.setValue(true, forKey: "movable")
            window.perform(NSSelectorFromString("performWindowDragWithEvent:"), with: currentEvent)
        }

        func endWindowMovement() {
            currentEventWindow?.setValue(false, forKey: "movable")
        }

        func performTitlebarDoubleClick() {
            guard let window = currentEventWindow else { return }
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "None":
                return
            case "Minimize":
                window.perform(NSSelectorFromString("performMiniaturize:"), with: nil)
            default:
                window.perform(NSSelectorFromString("performZoom:"), with: nil)
            }
        }

        private var currentEvent: NSObject? {
            CatalystWindowChrome.nsApplication?.value(forKey: "currentEvent") as? NSObject
        }

        private var currentEventWindow: NSObject? {
            currentEvent?.value(forKey: "window") as? NSObject
        }
    }
#endif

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
