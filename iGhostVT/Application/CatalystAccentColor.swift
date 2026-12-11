//
//  CatalystAccentColor.swift
//  iGhostVT
//

#if targetEnvironment(macCatalyst)
    import Foundation
    import ObjectiveC

    /// Overrides AppKit's `+[NSColor controlAccentColor]` and `NSApp._setAccentColor:`
    /// with the active theme accent so AppKit chrome matches UIKit tinting.
    enum CatalystAccentColor {
        /// Read from arbitrary AppKit drawing threads; guarded by `lock`.
        private nonisolated(unsafe) static var override: AnyObject?
        private static let lock = NSLock()
        private nonisolated(unsafe) static var overridePair: InterfaceAccent.Pair?
        private nonisolated(unsafe) static var applicationAccent: InterfaceAccent.Pair?

        @MainActor
        static func install() {
            guard let colorClass = NSClassFromString("NSColor"),
                  let metaclass = object_getClass(colorClass)
            else { return }
            let selector = sel_registerName("controlAccentColor")
            guard let method = class_getClassMethod(colorClass, selector) else { return }
            let original = method_getImplementation(method)
            typealias Original = @convention(c) (AnyObject, Selector) -> AnyObject
            let block: @convention(block) (AnyObject) -> AnyObject = { target in
                lock.lock()
                let chosen = override
                lock.unlock()
                return chosen ?? unsafeBitCast(original, to: Original.self)(target, selector)
            }
            class_replaceMethod(
                metaclass,
                selector,
                imp_implementationWithBlock(block),
                method_getTypeEncoding(method),
            )
            // Runs before UIApplicationMain; touching NSApp here would instantiate it too early.
            update(InterfaceAccent.current, includingApplication: false)
        }

        @MainActor
        static func update(_ pair: InterfaceAccent.Pair, includingApplication: Bool = true) {
            let changed = pair != overridePair
            if changed, let color = makeColor(pair) {
                overridePair = pair
                lock.lock()
                override = color
                lock.unlock()
            }
            if includingApplication, applicationAccent != pair {
                applicationAccent = pair
                setApplicationAccent(currentOverride)
            }
            guard changed else { return }
            NotificationCenter.default.post(
                name: Notification.Name("NSSystemColorsDidChangeNotification"),
                object: nil,
            )
        }

        private static var currentOverride: AnyObject? {
            lock.lock()
            defer { lock.unlock() }
            return override
        }
    }

    fileprivate extension CatalystAccentColor {
        static func makeColor(_ pair: InterfaceAccent.Pair) -> AnyObject? {
            guard let colorClass = NSClassFromString("NSColor") as? NSObject.Type else { return nil }
            let srgbSelector = sel_registerName("colorWithSRGBRed:green:blue:alpha:")
            let dynamicSelector = sel_registerName("colorWithName:dynamicProvider:")
            guard let srgbMethod = class_getClassMethod(colorClass, srgbSelector),
                  let dynamicMethod = class_getClassMethod(colorClass, dynamicSelector)
            else { return nil }
            typealias SRGB = @convention(c) (AnyObject, Selector, CGFloat, CGFloat, CGFloat, CGFloat) -> AnyObject
            typealias Provider = @convention(block) (AnyObject) -> AnyObject
            typealias Dynamic = @convention(c) (AnyObject, Selector, AnyObject?, Provider) -> AnyObject
            let srgb = unsafeBitCast(method_getImplementation(srgbMethod), to: SRGB.self)
            func color(_ rgb: InterfaceAccent.RGB) -> AnyObject {
                srgb(colorClass, srgbSelector, rgb.red, rgb.green, rgb.blue, 1)
            }
            let light = color(pair.light)
            let dark = color(pair.dark)
            let matchSelector = sel_registerName("bestMatchFromAppearancesWithNames:")
            let names = ["NSAppearanceNameAqua", "NSAppearanceNameDarkAqua"] as NSArray
            let provider: Provider = { appearance in
                guard appearance.responds(to: matchSelector),
                      let match = appearance.perform(matchSelector, with: names)?.takeUnretainedValue() as? String
                else { return light }
                return match == "NSAppearanceNameDarkAqua" ? dark : light
            }
            let dynamic = unsafeBitCast(method_getImplementation(dynamicMethod), to: Dynamic.self)
            return dynamic(colorClass, dynamicSelector, nil, provider)
        }

        @MainActor
        static func setApplicationAccent(_ color: AnyObject?) {
            guard let application = CatalystWindowChrome.nsApplication else { return }
            let setter = sel_registerName("_setAccentColor:")
            guard application.responds(to: setter) else { return }
            application.perform(setter, with: color)
        }
    }
#endif
